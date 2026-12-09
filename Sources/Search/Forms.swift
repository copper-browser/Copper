import WebKit

// What the page says about itself that a browser has to know: where the
// keyboard is, whether it is about to take the screen, and whether there is a
// sign-in on it — and when one has just been sent, so the password can be
// offered a place in the keychain.
//
// Filling goes through the field's own setter and fires the events a keystroke
// would. Assigning to .value behind a framework's back leaves it thinking the
// box is still empty, which is a sign-in button that stays grey.

final class FormRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeForms"

    weak var tab: Tab?

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }
        let frame = message.frameInfo
        MainActor.assumeIsolated {
            Tools.Frames.heard(message) // Fork (agent-frames): which frames this page has (Fork/MCP/Frames.swift)
            switch kind {
            case "form":
                break
            case "submit":
                tab?.sentSignIn(
                    user: body["user"] as? String ?? "",
                    password: body["password"] as? String ?? "",
                    fresh: body["fresh"] as? Bool ?? false, // Fork (new-password)
                    frame: frame // Fork (frame-autofill)
                )
                // Fork (uib): what was sent is no longer being picked — the
                // accounts list hanging from the box goes with it.
                tab?.fieldFocused(nil, frame: frame)
            case "settled":
                tab?.settleSignIn(navigated: false)
            case "otp":
                tab?.foundCodeBox() // Fork (auto-codes)
            case "frame":
                // Fork (frame-autofill): the page around an embedded frame
                // that has the caret, saying where the frame sits — and
                // which of its frames it is (form-origin).
                guard frame.isMainFrame, let rect = body["rect"] as? [String: Double],
                      let x = rect["x"], let y = rect["y"] else { return }
                tab?.frameMoved(CGPoint(x: x, y: y), at: (body["at"] as? NSNumber)?.intValue ?? -1)
            case "focus":
                focus(body, from: frame)
            case "fullscreen":
                tab?.immersed = body["on"] as? Bool ?? false
            case "forms":
                // Upgrade any frame (main or embedded) from `frameStub` to the
                // full forms script the first time a fillable field or caret appears.
                message.webView?.evaluateJavaScript(FormRelay.script, in: frame, in: .copper)
            default:
                break
            }
        }
    }

    /// Where the caret is, as a document's own forms script says it. Its own
    /// method so a frame's word, held until the page confirms it
    /// (Tab.focusFrom), can be heard again (Fork: form-origin).
    @MainActor
    func focus(_ body: [String: Any], from frame: WKFrameInfo) {
        let holding = (body["typing"] as? Bool ?? false) || body["rect"] is [String: Double]
        // Fork (frame-autofill, form-origin): a frame is believed once the page says the caret is in it.
        guard tab?.focusFrom(frame, holding: holding, at: (body["at"] as? NSNumber)?.intValue, body: body) == true else { return }
        // Fork (scroll-smooth): set only when it changes — the page says this
        // every frame it scrolls, and a published set redraws all the tab's views.
        let typing = body["typing"] as? Bool ?? false
        if tab?.typing != typing { tab?.typing = typing }
        // Which box the caret is in, and where it sits on the page —
        // so a list of accounts or vault fields can hang from it.
        var focused: FocusedField?
        if let field = body["field"] as? [String: Any],
           let raw = field["kind"] as? String {
            let known = FieldKind(rawValue: raw)
            let kind = known ?? .other
            let group = known == nil
                ? .other
                : FieldKind.Group(rawValue: field["group"] as? String ?? "") ?? kind.group
            focused = FocusedField(
                kind: kind,
                group: group,
                label: field["label"] as? String ?? ""
            )
            // Fork (new-password)
            focused?.role = (field["role"] as? String).flatMap(PasswordRole.init(rawValue:))
            if focused?.role?.makesPassword == true {
                focused?.rules = PasswordRules(
                    passwordrules: field["rules"] as? String ?? "",
                    minLength: (field["minLength"] as? NSNumber)?.intValue,
                    maxLength: (field["maxLength"] as? NSNumber)?.intValue
                )
            }
        }
        if let rect = body["rect"] as? [String: Double],
           let x = rect["x"], let y = rect["y"], let w = rect["w"], let h = rect["h"] {
            tab?.fieldFocused(
                CGRect(x: x, y: y, width: w, height: h),
                hint: body["hint"] as? String ?? "",
                field: focused,
                frame: frame
            )
        } else {
            tab?.fieldFocused(nil, hint: body["hint"] as? String ?? "", field: focused, frame: frame)
        }
    }

    /// Whether to keep claiming passkeys are possible here.
    ///
    /// They are not, and it isn't a matter of code: Apple gates Touch ID and
    /// iCloud passkeys inside a third-party WKWebView behind a managed
    /// entitlement, and the cross-device route over Bluetooth behind the same
    /// one. Measured on this machine, WebKit answers
    /// isUserVerifyingPlatformAuthenticatorAvailable() with false.
    ///
    /// Meanwhile the API object exists, so sites feature-detect it, offer the
    /// passkey path, and strand you there. Taking the object away is what sends
    /// them straight to the password — the one that works. Turn this back on
    /// from Settings the day the app is signed with the entitlement.
    static var passkeysOffered: Bool {
        get { Store.settings.bool(forKey: "passkeys") }
        set { Store.settings.set(newValue, forKey: "passkeys") }
    }

    /// Only the passkey object goes. navigator.credentials itself stays: sites
    /// use it for stored passwords too, and that half still works.
    static let withoutPasskeys = """
    (function () {
      try {
        Object.defineProperty(window, 'PublicKeyCredential', {
          value: undefined, configurable: true, writable: true
        });
      } catch (e) {
        try { delete window.PublicKeyCredential; } catch (ignored) {}
      }
    })();
    """

    /// Fork (agent-world): runs in Copper's own content world
    /// (`WKContentWorld.copper`, Fork/MCP/AgentWorld.swift), in every frame —
    /// the page's scripts can neither call `__officeForms` nor post to its
    /// handler, so what Copper hears about focus and sign-ins is what its
    /// own script saw.
    static let script = """
    (function () {
      if (window.__officeForms) return;

      // Fork (agent-frames): this document's name, on everything it says —
      // how Copper tells one frame's document from the next. An embedded
      // frame keeps the name its stub (`frameStub`) already gave it.
      var doc = (window.__officeFormsStub && window.__officeFormsStub.doc) ||
        Math.random().toString(36).slice(2) + Date.now().toString(36);
      function say(message) {
        message.doc = doc;
        window.webkit.messageHandlers.officeForms.postMessage(message);
      }

      // The password box, and the last box before it that could hold a name.
      function pair() {
        var boxes = document.querySelectorAll('input[type="password"]');
        var pass = null;
        for (var p = 0; p < boxes.length; p++) {
          var b = boxes[p];
          var r = b.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) { pass = b; break; }
        }
        if (!pass) return null;
        var scope = pass.form || (pass.closest && pass.closest('form')) || document;
        var all = scope.querySelectorAll('input');
        var user = null;
        for (var i = 0; i < all.length; i++) {
          if (all[i] === pass) break;
          var kind = (all[i].type || 'text').toLowerCase();
          if (kind === 'text' || kind === 'email' || kind === 'tel') user = all[i];
        }
        return { user: user, pass: pass };
      }

      // Fork (secret-redact): the boxes Copper put a secret into — a password,
      // a one-time code, a new password, a card's number or code, a hidden
      // vault field. Kept in Copper's own world, where the page can't reach
      // it; the agent's page readers (Page.helper, Ultrafast.script) print
      // such a box's value as a placeholder, never as itself.
      var secretFields = window.__copperSecretFields || (window.__copperSecretFields = new WeakSet());
      var secretKinds = { password: 1, otp: 1, cardNumber: 1, cardCode: 1, ssn: 1 };
      function hide(box) { try { if (box) secretFields.add(box); } catch (e) {} }

      function put(box, value) {
        if (!box) return;
        var tag = (box.tagName || '').toLowerCase();
        if (tag === 'select') {
          box.value = String(value);
          box.dispatchEvent(new Event('change', { bubbles: true }));
          return;
        }
        var prototype = tag === 'textarea'
          ? window.HTMLTextAreaElement.prototype
          : window.HTMLInputElement.prototype;
        var setter = Object.getOwnPropertyDescriptor(prototype, 'value');
        if (setter && setter.set) { setter.set.call(box, value); } else { box.value = value; }
        box.dispatchEvent(new Event('input', { bubbles: true }));
        box.dispatchEvent(new Event('change', { bubbles: true }));
        box.dispatchEvent(new Event('keyup', { bubbles: true }));
        box.dispatchEvent(new Event('blur', { bubbles: true }));
      }

      // What was typed by hand and not yet sent, box by box. A page whose
      // boxes still hold it is not put to sleep: waking it couldn't bring
      // that back. A box emptied by sending — a chat's composer — no longer
      // counts, and neither does a search box.
      var typed = [];
      document.addEventListener('input', function (e) {
        if (!e.isTrusted) return;
        var el = e.target;
        if (!el || typed.indexOf(el) >= 0) return;
        typed.push(el);
        if (typed.length > 40) typed.shift();
      }, true);
      function unsaved() {
        for (var i = 0; i < typed.length; i++) {
          var el = typed[i];
          if (!el.isConnected) continue;
          var tag = (el.tagName || '').toLowerCase();
          if (tag === 'textarea') {
            if (el.value.trim() && el.value !== el.defaultValue) return true;
          } else if (tag === 'input') {
            var kind = (el.type || 'text').toLowerCase();
            if (['text', 'email', 'url', 'tel', 'number'].indexOf(kind) < 0) continue;
            if (el.value.trim() && el.value !== el.defaultValue) return true;
          } else if (el.isContentEditable) {
            if ((el.textContent || '').trim()) return true;
          }
        }
        return false;
      }

      function visible(box) {
        if (!box || box.hidden) return false;
        var r = box.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        var style = window.getComputedStyle(box);
        return style.display !== 'none' && style.visibility !== 'hidden' &&
          style.opacity !== '0';
      }

      function groupFor(kind) {
        if (['username', 'password', 'otp'].indexOf(kind) >= 0) return 'login';
        if (['cardNumber', 'cardName', 'cardExpMonth', 'cardExpYear', 'cardExp',
             'cardCode', 'cardBrand'].indexOf(kind) >= 0) return 'card';
        if (kind === 'other') return 'other';
        return 'identity';
      }

      function control(el) {
        if (!el || !visible(el)) return false;
        var tag = (el.tagName || '').toLowerCase();
        if (['input', 'select', 'textarea'].indexOf(tag) < 0) return false;
        if (tag !== 'input') return true;
        var type = (el.type || 'text').toLowerCase();
        return ['hidden', 'checkbox', 'radio', 'submit', 'button', 'reset',
                'image', 'file', 'range', 'color', 'search'].indexOf(type) < 0;
      }

      function labelParts(el) {
        var parts = [];
        function add(value) {
          value = (value || '').replace(/\\s+/g, ' ').trim();
          if (value && parts.indexOf(value) < 0) parts.push(value);
        }
        var id = el.id || '';
        if (id) {
          var labels = document.getElementsByTagName('label');
          for (var i = 0; i < labels.length; i++) {
            if (labels[i].htmlFor === id) add(ownText(labels[i]));
          }
        }
        // A label wrapped around a select would otherwise read as every
        // option in it — "Country United States Canada" says "unit" too.
        var wrapping = el.closest && el.closest('label');
        if (wrapping) add(ownText(wrapping));
        var described = el.getAttribute('aria-labelledby') || '';
        described.split(/\\s+/).forEach(function (name) {
          if (name) {
            var node = document.getElementById(name);
            if (node) add(node.innerText || node.textContent);
          }
        });
        add(el.getAttribute('aria-label'));
        add(el.getAttribute('placeholder'));
        add(el.name);
        add(id);
        return parts;
      }

      // A label's words without the words of the controls inside it.
      function ownText(node) {
        var copy = node.cloneNode(true);
        var inner = copy.querySelectorAll('input, select, textarea, option');
        for (var i = 0; i < inner.length; i++) {
          if (inner[i].parentNode) inner[i].parentNode.removeChild(inner[i]);
        }
        return copy.innerText || copy.textContent || '';
      }

      function fieldLabel(el) {
        var parts = labelParts(el);
        return parts.length ? parts[0] : '';
      }

      // Fork (new-password): which part a password box plays on a form that
      // makes a new password — the one you have now, the new one, or the new
      // one again. The autocomplete promise first, then the box's own words,
      // then where it sits: a change form is almost always old, new, again.
      var confirmClue = /confirm|re.?enter|re.?type|repeat|again|verif|pass(?:word)?[ _-]?2(?![0-9])|passconf|pw2/;
      var currentClue = /(^|[^a-z])(old|current|existing|previous)([^a-z]|$)|old.?pass|curr(?:ent)?.?pass|existing.?pass|pass(?:word)?[ _-]?0(?![0-9])/;
      var newClue = /(^|[^a-z])new([^a-z]|$)|new.?pass|create|choose|sign.?up|register/;
      // "password1" names the new box only beside a second one; alone it
      // is as likely a sign-in's.
      var numberedClue = /pass(?:word)?[ _-]?1(?![0-9])/;

      function passwordClue(el, several) {
        var promise = (el.autocomplete || el.getAttribute('autocomplete') || '').toLowerCase();
        var clues = labelParts(el).join(' ').toLowerCase();
        if (/(^|\\s)current-password(\\s|$)/.test(promise)) return 'current';
        // Sites promise new-password on both boxes; the words tell them apart.
        if (/(^|\\s)new-password(\\s|$)/.test(promise)) return confirmClue.test(clues) ? 'confirm' : 'new';
        if (confirmClue.test(clues)) return several ? 'confirm' : null;
        if (currentClue.test(clues)) return 'current';
        if (newClue.test(clues) || (several && numberedClue.test(clues))) return 'new';
        return null;
      }

      function visiblePasswords(scope) {
        var boxes = scope.querySelectorAll('input[type="password"]');
        var result = [];
        for (var i = 0; i < boxes.length; i++) if (visible(boxes[i])) result.push(boxes[i]);
        return result;
      }

      // The form a password box belongs to: its <form>, or the nearest
      // ancestor holding more than one password box.
      function passwordForm(el) {
        var scope = el.form || (el.closest && el.closest('form'));
        if (!scope) {
          var ancestor = el.parentElement;
          for (var level = 0; ancestor && level < 6; level++, ancestor = ancestor.parentElement) {
            if (ancestor.querySelectorAll('input[type="password"]').length >= 2) { scope = ancestor; break; }
          }
        }
        var boxes = scope ? visiblePasswords(scope) : [el];
        if (boxes.indexOf(el) < 0) boxes = [el];
        return { scope: scope || el.parentElement || document, boxes: boxes, roles: passwordRoles(boxes) };
      }

      function passwordRoles(boxes) {
        var n = boxes.length;
        var roles = boxes.map(function (box) { return passwordClue(box, n > 1); });
        if (n === 1) return [roles[0] === 'confirm' ? 'new' : roles[0]];
        var fresh = -1;
        for (var i = 0; i < n; i++) {
          if (roles[i] !== 'new') continue;
          // A second box promised new is the first one's echo.
          if (fresh >= 0) roles[i] = 'confirm'; else fresh = i;
        }
        if (fresh < 0) {
          var current = roles.indexOf('current'), confirm = roles.indexOf('confirm');
          for (var j = 0; j < n && fresh < 0; j++) {
            if (roles[j] !== null) continue;
            if (current >= 0 && j > current) fresh = j;
            else if (current < 0 && confirm >= 0 && j < confirm) fresh = j;
          }
          // Nothing said at all: two boxes are new and again, three or
          // more are old, new and again.
          if (fresh < 0 && current < 0 && confirm < 0) fresh = n === 2 ? 0 : 1;
          if (fresh < 0) return roles;
          roles[fresh] = 'new';
        }
        for (var k = 0; k < n; k++) {
          if (roles[k] === null) roles[k] = k < fresh ? 'current' : 'confirm';
        }
        return roles;
      }

      function passwordRole(el) {
        var form = passwordForm(el);
        return form.roles[form.boxes.indexOf(el)] || null;
      }

      // The form on the page that makes a new password, if there is one:
      // the one `near` is in, else the caret's, else the first on the page.
      function freshForm(near) {
        function check(el) {
          if (!el || (el.tagName || '').toLowerCase() !== 'input') return null;
          var form = passwordForm(el);
          return form.roles.indexOf('new') >= 0 ? form : null;
        }
        if (near) {
          var scope = near.form || (near.closest && near.closest('form')) ||
            ((near.tagName || '').toLowerCase() === 'form' ? near : null);
          if (scope) {
            var inside = visiblePasswords(scope);
            return inside.length ? check(inside[0]) : null;
          }
          // A button outside any form answers for the box with the caret,
          // not for a sign-up form elsewhere on the page.
          var caretAt = document.activeElement;
          return caretAt && (caretAt.type || '').toLowerCase() === 'password' ? check(caretAt) : null;
        }
        var active = document.activeElement;
        if (active && (active.type || '').toLowerCase() === 'password') {
          var mine = check(active);
          if (mine) return mine;
        }
        var all = visiblePasswords(document);
        for (var i = 0; i < all.length; i++) {
          var found = check(all[i]);
          if (found) return found;
        }
        return null;
      }

      // What the new boxes say a password may be.
      function rulesOf(form) {
        var rules = '', least = 0, most = 0;
        for (var i = 0; i < form.boxes.length; i++) {
          if (form.roles[i] !== 'new' && form.roles[i] !== 'confirm') continue;
          var box = form.boxes[i];
          var said = box.getAttribute('passwordrules');
          if (said && !rules) rules = said;
          if (box.minLength > 0) least = Math.max(least, box.minLength);
          if (box.maxLength > 0) most = most ? Math.min(most, box.maxLength) : box.maxLength;
        }
        return { rules: rules, minLength: least, maxLength: most };
      }

      // Whose password it is: a box promised to hold the username (change
      // forms are told to carry a hidden one), the name box before the
      // first password box, or an address printed nearby.
      function accountOf(form) {
        var inputs = form.scope.querySelectorAll ? form.scope.querySelectorAll('input') : [];
        for (var i = 0; i < inputs.length; i++) {
          var promise = (inputs[i].getAttribute('autocomplete') || '').toLowerCase();
          if (/(^|\\s)username(\\s|$)/.test(promise) && inputs[i].value) return inputs[i].value.trim();
        }
        var user = null;
        for (var j = 0; j < inputs.length; j++) {
          if (inputs[j] === form.boxes[0]) break;
          var kind = (inputs[j].type || 'text').toLowerCase();
          if ((kind === 'text' || kind === 'email' || kind === 'tel') && visible(inputs[j])) user = inputs[j];
        }
        if (user && user.value) return user.value.trim();
        return hint({ user: null, pass: form.boxes[0] });
      }

      function newPasswordInfo() {
        var form = freshForm();
        if (!form) return { found: false };
        var rules = rulesOf(form);
        var current = null;
        for (var i = 0; i < form.boxes.length; i++) {
          if (form.roles[i] === 'current') { current = form.boxes[i]; break; }
        }
        return {
          found: true, user: accountOf(form), rules: rules.rules,
          minLength: rules.minLength, maxLength: rules.maxLength,
          current: !!current, currentEmpty: !!current && !current.value
        };
      }

      // The new password into the new box and every box that repeats it;
      // the one you have now only into an empty current box, when given.
      function fillNewPassword(password, old) {
        var form = freshForm();
        if (!form) return 0;
        var filled = 0;
        for (var i = 0; i < form.boxes.length; i++) {
          var role = form.roles[i];
          if (role === 'new' || role === 'confirm') { hide(form.boxes[i]); put(form.boxes[i], password); filled++; }
          else if (role === 'current' && old && !form.boxes[i].value) { hide(form.boxes[i]); put(form.boxes[i], old); }
        }
        return filled;
      }

      function autocompleteKind(el) {
        var value = (el.autocomplete || el.getAttribute('autocomplete') || '').toLowerCase();
        var tokens = value.split(/\\s+/);
        var names = {
          'cc-number': 'cardNumber', 'cc-name': 'cardName', 'cc-exp': 'cardExp',
          'cc-exp-month': 'cardExpMonth', 'cc-exp-year': 'cardExpYear',
          'cc-csc': 'cardCode', 'cc-type': 'cardBrand',
          'given-name': 'firstName', 'additional-name': 'middleName',
          'family-name': 'lastName', 'name': 'fullName', 'email': 'email',
          'tel': 'phone', 'tel-national': 'phone', 'organization': 'company',
          'street-address': 'address1', 'address-line1': 'address1',
          'address-line2': 'address2', 'address-line3': 'address3',
          'address-level1': 'state', 'address-level2': 'city',
          'postal-code': 'postalCode', 'country': 'country',
          'country-name': 'country', 'username': 'username',
          'current-password': 'password', 'new-password': 'password',
          'one-time-code': 'otp'
        };
        for (var i = tokens.length - 1; i >= 0; i--) {
          if (names[tokens[i]]) return names[tokens[i]];
        }
        return null;
      }

      function regexKind(el) {
        var clues = labelParts(el).join(' ').toLowerCase();
        if (/user.?name|user.?id|login/.test(clues)) return 'username';
        if (/otp|one.?time|totp|2fa|mfa|verification.?code/.test(clues)) return 'otp';
        if (/card.?holder|card.?name|name.?on.?card/.test(clues)) return 'cardName';
        if (/exp(?:iration|iry)?[ ._-]*month|exp.?month|month.*exp/.test(clues)) return 'cardExpMonth';
        if (/exp(?:iration|iry)?[ ._-]*(?:year)|exp.?year|year.*exp/.test(clues)) return 'cardExpYear';
        if (/cc.?type|card.?brand|brand/.test(clues)) return 'cardBrand';
        if (/cc.?exp|expir|expdate|(^|[^a-z])exp([^a-z]|$)/.test(clues)) return 'cardExp';
        if (/cvv|cvc|csc|security[ ._-]*code/.test(clues)) return 'cardCode';
        if (/card.?number|ccnum|\\bpan\\b/.test(clues)) return 'cardNumber';
        if (/first.?name|fname|given/.test(clues)) return 'firstName';
        if (/middle.?name|mname/.test(clues)) return 'middleName';
        if (/last.?name|lname|surname|family/.test(clues)) return 'lastName';
        if (/full.?name|^name$/.test(clues)) return 'fullName';
        if (/street|address[ ._-]*(?:line[ ._-]*)?1|addr1/.test(clues)) return 'address1';
        if (/\\bapt\\b|\\bsuite\\b|\\bunit\\b|address[ ._-]*(?:line[ ._-]*)?2|addr2/.test(clues)) return 'address2';
        if (/address[ ._-]*(?:line[ ._-]*)?3|addr3/.test(clues)) return 'address3';
        if (/\\bcity\\b|\\btown\\b|locality/.test(clues)) return 'city';
        if (/\\bstate\\b|province|\\bregion\\b/.test(clues)) return 'state';
        if (/country/.test(clues)) return 'country';
        if (/zip|postal/.test(clues)) return 'postalCode';
        if (/phone|\\btel\\b|mobile/.test(clues)) return 'phone';
        if (/company|organi[sz]ation/.test(clues)) return 'company';
        if (/ssn|social/.test(clues)) return 'ssn';
        if (/passport/.test(clues)) return 'passportNumber';
        if (/licen[cs]e/.test(clues)) return 'licenseNumber';
        return null;
      }

      function selectKind(kind) {
        return ['state', 'country', 'cardExpMonth', 'cardExpYear', 'cardBrand']
          .indexOf(kind) >= 0;
      }

      function classifyCore(el) {
        if (!control(el)) return null;
        var tag = (el.tagName || '').toLowerCase();
        var type = (el.type || 'text').toLowerCase();
        var both = pair();
        var kind = null;
        // A password box is always a password, and the first box of a login
        // pair is its username even when its type says email or tel.
        if (tag === 'input' && type === 'password') kind = 'password';
        else if (both && both.user === el) kind = 'username';
        else kind = autocompleteKind(el);
        if (!kind) {
          if (tag === 'input' && type === 'email') kind = 'email';
          else if (tag === 'input' && type === 'tel') kind = 'phone';
          else kind = regexKind(el);
        }
        if (!kind || (tag === 'select' && !selectKind(kind))) return null;
        var result = { kind: kind, group: groupFor(kind), label: fieldLabel(el) };
        if (tag === 'input' && type === 'password') {
          var role = passwordRole(el); // Fork (new-password)
          if (role) result.role = role;
        }
        return result;
      }

      function controlsIn(scope) {
        if (!scope || !scope.querySelectorAll) return [];
        return scope.querySelectorAll('input, select, textarea');
      }

      function hasClassified(scope, except) {
        var controls = controlsIn(scope);
        for (var i = 0; i < controls.length; i++) {
          if (controls[i] !== except && classifyCore(controls[i])) return true;
        }
        return false;
      }

      function classify(el) {
        var result = classifyCore(el);
        if (result) return result;
        var tag = el && (el.tagName || '').toLowerCase();
        var type = el && (el.type || 'text').toLowerCase();
        // Keep unlabelled custom text boxes available to the field picker when
        // they live beside at least one recognised field in the same form.
        if (control(el) && tag === 'input' && type === 'text' &&
            el.form && hasClassified(el.form, el)) {
          return { kind: 'other', group: 'other', label: fieldLabel(el) };
        }
        return null;
      }

      // Shared non-OTP exclusions used by both single-box and split-box OTP detection.
      // Normalize camelCase / snake_case / kebab-case before word-boundary matching so
      // otp_code, mfaCode, totp_code, 2fa_code, and twoFactorCode match while "footprint" does not.
      var otpClues = /\\b(?:otp|one.?time|totp|2fa|mfa|two.?(?:factor|step)|verification.?code|authenticat\\w*)\\b/i;
      var nonOTPAC = /(^|\\s)(postal-code|zip|cc-csc|cc-number|cc-exp|street-address|address-[a-z0-9-]+|tel|email|username|current-password|new-password)(\\s|$)/i;
      var nonOTPLabel = /(postal|zip|promo|coupon|discount|voucher|referral|gift|cvv|cvc|csc|country.?code|area.?code|currency)/i;

      function normLabel(s) {
        return String(s || '')
          .replace(/([a-z])([A-Z])/g, '$1 $2')
          .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
          .replace(/[_\\-.]+/g, ' ');
      }

      function inputLabelText(input) {
        var parts = [
          input.name,
          input.id,
          input.getAttribute('aria-label'),
          input.getAttribute('placeholder'),
          input.autocomplete || input.getAttribute('autocomplete')
        ];
        if (input.labels && input.labels.length) {
          for (var i = 0; i < input.labels.length; i++) parts.push(input.labels[i].textContent || '');
        }
        var lb = input.getAttribute('aria-labelledby');
        if (lb) {
          var ids = lb.trim().split(/\\s+/);
          for (var j = 0; j < ids.length; j++) {
            var el = document.getElementById(ids[j]);
            if (el) parts.push(el.textContent || '');
          }
        }
        return normLabel(parts.join(' '));
      }

      function isRejectedOTPInput(input) {
        var autocomplete = (input.autocomplete || input.getAttribute('autocomplete') || '').toLowerCase();
        if (/(^|\\s)one-time-code(\\s|$)/.test(autocomplete)) return false;
        if (nonOTPAC.test(autocomplete)) return true;
        return nonOTPLabel.test(inputLabelText(input));
      }

      function isRejectedOTPContainer(container) {
        // Walk up enclosing group/form ancestors (up to 6 levels, stopping before body)
        // so wrapper elements like <div aria-label="Postal code"><div>six inputs</div></div> are rejected.
        var cur = container;
        for (var depth = 0; cur && cur !== document.body && cur !== document.documentElement && depth < 6; depth++) {
          var ctx = [
            cur.id,
            cur.getAttribute && cur.getAttribute('aria-label'),
            cur.getAttribute && cur.getAttribute('data-testid')
          ];
          if (cur.tagName === 'FIELDSET') {
            var leg = cur.querySelector('legend');
            if (leg) ctx.push(leg.textContent || '');
          }
          var lb = cur.getAttribute && cur.getAttribute('aria-labelledby');
          if (lb) {
            var ids = lb.trim().split(/\\s+/);
            for (var j = 0; j < ids.length; j++) {
              var el = document.getElementById(ids[j]);
              if (el) ctx.push(el.textContent || '');
            }
          }
          if (depth <= 2) {
            var txt = (cur.textContent || '').trim();
            if (txt && txt.length <= 160) ctx.push(txt);
          }
          var joined = normLabel(ctx.join(' '));
          if (otpClues.test(joined)) return false;
          if (nonOTPLabel.test(joined)) return true;
          if (cur.tagName === 'FORM') break;
          cur = cur.parentElement;
        }
        return false;
      }

      // The one-time-code box sites call by several names. Prefer the
      // autocomplete promise, then strict 2FA clues — never generic "code"
      // fields like postal-code, coupon/promo code, or card security code.
      // Cheap attribute checks run before visible() so plainOTP() stays cheap on large DOMs.
      function otpField() {
        var inputs = document.querySelectorAll('input');
        var fallback = null;
        for (var i = 0; i < inputs.length; i++) {
          var input = inputs[i];
          var autocomplete = (input.autocomplete || input.getAttribute('autocomplete') || '').toLowerCase();
          if (/(^|\\s)one-time-code(\\s|$)/.test(autocomplete)) {
            if (visible(input)) return input;
            continue;
          }
          if (fallback || nonOTPAC.test(autocomplete)) continue;
          var kind = (input.type || 'text').toLowerCase();
          var inputmode = (input.inputMode || input.getAttribute('inputmode') || '').toLowerCase();
          var eligible = ['text', 'tel', 'number'].indexOf(kind) >= 0 ||
            inputmode === 'numeric' || inputmode === 'tel';
          if (!eligible) continue;
          var labels = inputLabelText(input);
          if (nonOTPLabel.test(labels)) continue;
          if (otpClues.test(labels) && visible(input)) fallback = input;
        }
        return fallback;
      }

      // Some sign-in pages use one box for each digit. Find the nearest
      // ancestor that contains a complete, visible run of those boxes.
      // Check maxlength and non-OTP exclusions before visible() to avoid unnecessary layout reads.
      function splitOTPFields() {
        var inputs = document.querySelectorAll('input');
        var singles = [];
        for (var i = 0; i < inputs.length; i++) {
          var input = inputs[i];
          if (input.maxLength !== 1 && input.getAttribute('maxlength') !== '1') continue;
          if (isRejectedOTPInput(input)) continue;
          if (!visible(input)) continue;
          singles.push(input);
        }
        for (var first = 0; first < singles.length; first++) {
          var container = singles[first].parentElement;
          while (container && container !== document.documentElement) {
            var inside = [];
            for (var j = 0; j < singles.length; j++) {
              if (container.contains(singles[j])) inside.push(singles[j]);
            }
            if (inside.length >= 6 && inside.length <= 8) {
              if (isRejectedOTPContainer(container)) break;
              return inside;
            }
            container = container.parentElement;
          }
        }
        return null;
      }

      // A box that is surely the two-step code's, not a promo or a card's:
      // the autocomplete promise, a row of one-digit boxes, or a name that
      // says so. Only this one is filled without a click. Asked whenever the
      // page changes, so attributes are read first and layout only for a
      // box that already looks like one.
      var allInputs = document.getElementsByTagName('input');
      function plainOTP() {
        if (!allInputs.length) return false;
        return !!(splitOTPFields() || otpField());
      }

      var stateNames = {
        AL: 'Alabama', AK: 'Alaska', AZ: 'Arizona', AR: 'Arkansas', CA: 'California',
        CO: 'Colorado', CT: 'Connecticut', DE: 'Delaware', FL: 'Florida', GA: 'Georgia',
        HI: 'Hawaii', ID: 'Idaho', IL: 'Illinois', IN: 'Indiana', IA: 'Iowa', KS: 'Kansas',
        KY: 'Kentucky', LA: 'Louisiana', ME: 'Maine', MD: 'Maryland', MA: 'Massachusetts',
        MI: 'Michigan', MN: 'Minnesota', MS: 'Mississippi', MO: 'Missouri', MT: 'Montana',
        NE: 'Nebraska', NV: 'Nevada', NH: 'New Hampshire', NJ: 'New Jersey', NM: 'New Mexico',
        NY: 'New York', NC: 'North Carolina', ND: 'North Dakota', OH: 'Ohio', OK: 'Oklahoma',
        OR: 'Oregon', PA: 'Pennsylvania', RI: 'Rhode Island', SC: 'South Carolina',
        SD: 'South Dakota', TN: 'Tennessee', TX: 'Texas', UT: 'Utah', VT: 'Vermont',
        VA: 'Virginia', WA: 'Washington', WV: 'West Virginia', WI: 'Wisconsin',
        WY: 'Wyoming', DC: 'District of Columbia'
      };
      var countryNames = {
        US: 'United States', GB: 'United Kingdom', UK: 'United Kingdom', CA: 'Canada',
        DE: 'Germany', FR: 'France', ES: 'Spain', IT: 'Italy', NL: 'Netherlands',
        AU: 'Australia', MX: 'Mexico', BR: 'Brazil', JP: 'Japan', IN: 'India', CH: 'Switzerland',
        SE: 'Sweden', NO: 'Norway', DK: 'Denmark', IE: 'Ireland', PT: 'Portugal', BE: 'Belgium',
        AT: 'Austria'
      };

      function sameValue(a, b) {
        return String(a || '').trim().toLowerCase() === String(b || '').trim().toLowerCase();
      }

      function selectValues(kind, wanted) {
        var value = String(wanted == null ? '' : wanted).trim();
        var values = [value];
        function add(value) {
          if (values.indexOf(value) < 0) values.push(value);
        }
        if (kind === 'state') {
          var state = stateNames[value.toUpperCase()];
          if (state) add(state);
          for (var stateCode in stateNames) {
            if (stateNames.hasOwnProperty(stateCode) && sameValue(stateNames[stateCode], value)) add(stateCode);
          }
        }
        if (kind === 'country') {
          var country = countryNames[value.toUpperCase()];
          if (country) add(country);
          for (var countryCode in countryNames) {
            if (countryNames.hasOwnProperty(countryCode) && sameValue(countryNames[countryCode], value)) add(countryCode);
          }
        }
        if (kind === 'cardExpMonth') {
          var month = parseInt(value, 10);
          var months = {
            1: 'January', 2: 'February', 3: 'March', 4: 'April', 5: 'May', 6: 'June',
            7: 'July', 8: 'August', 9: 'September', 10: 'October', 11: 'November', 12: 'December'
          };
          if (!(month >= 1 && month <= 12)) {
            for (var monthNumber in months) {
              if (months.hasOwnProperty(monthNumber) &&
                  (sameValue(months[monthNumber], value) ||
                   sameValue(months[monthNumber].slice(0, 3), value))) {
                month = parseInt(monthNumber, 10);
                break;
              }
            }
          }
          if (month >= 1 && month <= 12) {
            add(String(month));
            add(month < 10 ? '0' + month : String(month));
            add(months[month]);
            add(months[month].slice(0, 3));
          }
        }
        if (kind === 'cardExpYear') {
          var year = parseInt(value, 10);
          if (year >= 0) {
            if (year < 100) add(String(2000 + year));
            else add(String(year).slice(-2));
          }
        }
        return values;
      }

      function selectChoice(box, kind, wanted) {
        var choices = selectValues(kind, wanted);
        var options = box.options || [];
        for (var i = 0; i < options.length; i++) {
          for (var j = 0; j < choices.length; j++) {
            if (sameValue(options[i].value, choices[j]) || sameValue(options[i].text, choices[j])) {
              return options[i].value;
            }
          }
        }
        return null;
      }

      function expiryParts(value) {
        var text = String(value == null ? '' : value).trim();
        var pieces = text.split(/[\\/\\-\\s]+/);
        if (pieces.length >= 2) return { month: pieces[0], year: pieces[1] };
        var digits = text.replace(/[^0-9]/g, '');
        if (digits.length >= 6) return { month: digits.slice(0, 2), year: digits.slice(2) };
        if (digits.length >= 4) return { month: digits.slice(0, 2), year: digits.slice(2) };
        return { month: text, year: '' };
      }

      function expiryValue(value, box) {
        var parts = expiryParts(value);
        var placeholder = box.getAttribute('placeholder') || '';
        var four = (box.maxLength >= 7) || /Y{4}/i.test(placeholder);
        var year = String(parts.year || '');
        if (four && year.length === 2) year = '20' + year;
        if (!four && year.length > 2) year = year.slice(-2);
        var month = String(parts.month || '');
        if (month.length === 1) month = '0' + month;
        var separator = /\\s\\/|\\/\\s/.test(placeholder) ? ' / ' : '/';
        return month + separator + year;
      }

      function fillScope() {
        var active = document.activeElement;
        if (active && active.form) return active.form;
        var ancestor = active && active.parentElement;
        for (var level = 0; ancestor && level < 4; level++, ancestor = ancestor.parentElement) {
          var controls = controlsIn(ancestor);
          var found = 0;
          for (var i = 0; i < controls.length; i++) {
            if (classify(controls[i])) found++;
          }
          if (found >= 2) return ancestor;
        }
        return document;
      }

      function controlsForScope(scope) {
        return controlsIn(scope || document);
      }

      function fillValues(values) {
        if (!values) return 0;
        var scope = fillScope();
        var controls = controlsForScope(scope);
        var infos = [];
        var hasNameParts = false;
        for (var i = 0; i < controls.length; i++) {
          var info = classify(controls[i]);
          infos.push(info);
          if (info && (info.kind === 'firstName' || info.kind === 'lastName')) hasNameParts = true;
        }
        var active = document.activeElement;
        var filled = 0;
        for (var j = 0; j < controls.length; j++) {
          var box = controls[j];
          var info = infos[j];
          if (!info || (info.kind === 'fullName' && hasNameParts)) continue;
          var wanted = values[info.kind];
          if (wanted == null && info.kind === 'cardExpMonth' && values.cardExp != null) {
            wanted = expiryParts(values.cardExp).month;
          }
          if (wanted == null && info.kind === 'cardExpYear' && values.cardExp != null) {
            wanted = expiryParts(values.cardExp).year;
          }
          if (wanted == null) continue;
          var tag = (box.tagName || '').toLowerCase();
          var password = tag === 'input' && (box.type || '').toLowerCase() === 'password';
          if (box.value && box !== active && !password) continue;
          if (info.kind === 'cardExp') wanted = expiryValue(wanted, box);
          if (info.kind === 'cardExpYear' && tag !== 'select') {
            var yearText = String(wanted);
            var placeholder = box.getAttribute('placeholder') || '';
            var twoDigit = box.maxLength === 2 || /Y{2}(?!Y)/i.test(placeholder);
            wanted = twoDigit ? yearText.slice(-2) :
              (yearText.length === 2 ? '20' + yearText : yearText);
          }
          if (tag === 'select') {
            var choice = selectChoice(box, info.kind, wanted);
            if (choice == null) continue;
            put(box, choice);
          } else {
            if (secretKinds[info.kind]) hide(box);
            put(box, wanted);
          }
          filled++;
        }
        return filled;
      }

      function fillFocused(value, secret) {
        var active = document.activeElement;
        if (!active || ['input', 'select', 'textarea'].indexOf((active.tagName || '').toLowerCase()) < 0) return false;
        if (secret) hide(active);
        put(active, value);
        return true;
      }

      function normalised(value) {
        return String(value || '').toLowerCase().replace(/[\\s\\-_:*]/g, '');
      }

      function fillField(label, value, secret) {
        var wanted = normalised(label);
        if (!wanted) return false;
        var controls = document.querySelectorAll('input, select, textarea');
        for (var i = 0; i < controls.length; i++) {
          var info = classify(controls[i]);
          if (!info) continue;
          var have = normalised(info.label);
          if (have && (have.indexOf(wanted) >= 0 || wanted.indexOf(have) >= 0)) {
            var tag = (controls[i].tagName || '').toLowerCase();
            if (tag === 'select') {
              var choice = selectChoice(controls[i], info.kind, value);
              if (choice == null) continue;
              put(controls[i], choice);
            } else {
              if (secret || secretKinds[info.kind]) hide(controls[i]);
              put(controls[i], info.kind === 'cardExp' ? expiryValue(value, controls[i]) : value);
            }
            return true;
          }
        }
        return false;
      }

      function hasFields(group) {
        var controls = document.querySelectorAll('input, select, textarea');
        for (var i = 0; i < controls.length; i++) {
          if (!visible(controls[i])) continue;
          var info = classify(controls[i]);
          if (info && info.group === group) return true;
        }
        return false;
      }

      function fieldsPresent() {
        var controls = document.querySelectorAll('input, select, textarea');
        var seen = {};
        var result = [];
        for (var i = 0; i < controls.length; i++) {
          if (!visible(controls[i])) continue;
          var info = classify(controls[i]);
          if (info && !seen[info.kind]) {
            seen[info.kind] = true;
            result.push(info.kind);
          }
        }
        return result;
      }

      // Enter on `field`, then its form sent, else the nearest button clicked.
      function submitFrom(field) {
        ['keydown', 'keypress', 'keyup'].forEach(function (kind) {
          var event = new KeyboardEvent(kind, {
            key: 'Enter', code: 'Enter', keyCode: 13, which: 13,
            bubbles: true, cancelable: true
          });
          try { Object.defineProperty(event, 'keyCode', { value: 13 }); } catch (ignored) {}
          try { Object.defineProperty(event, 'which', { value: 13 }); } catch (ignored) {}
          field.dispatchEvent(event);
        });
        if (field.form) {
          if (typeof field.form.requestSubmit === 'function') {
            field.form.requestSubmit();
          } else if (typeof field.form.submit === 'function') {
            field.form.submit();
          } else {
            return false;
          }
          return true;
        }
        var container = field.parentElement;
        while (container) {
          var button = container.querySelector(
            'button[type="submit"], input[type="submit"], button'
          );
          if (button) {
            button.click();
            return true;
          }
          container = container.parentElement;
        }
        return false;
      }

      // Fork (secret-redact): the same account, however the page wrote it —
      // "Ann@x.com " is ann@x.com, and a box that holds only the name before
      // the @ holds that account too.
      function sameAccount(held, user) {
        var a = String(held || '').trim().toLowerCase(), b = String(user || '').trim().toLowerCase();
        if (!a || !b || a === b) return true;
        return a.indexOf('@') < 0 && b.split('@')[0] === a;
      }

      // Fork (secret-redact): an agent's sign-in (SignIn.swift). The password
      // goes only into a real password box, only beside the account it
      // belongs to, and stays only there. Answers 'ok' or why nothing was
      // left on the page: 'no-fields', 'not-password' (the box it would go
      // into is no password box), 'hidden-password' (the password box is
      // not shown yet: a sign-in that asks for the account first), 'other-account' (the account box holds
      // someone else), 'echoed' (the page copied it into another box or
      // turned its box to text: every copy, and the box, emptied again).
      function signIn(user, password) {
        var both = pair();
        if (!both) return 'no-fields';
        var box = both.pass;
        function isPassword(el) {
          return !!el && (el.tagName || '').toLowerCase() === 'input' &&
            String(el.type).toLowerCase() === 'password' &&
            String(el.getAttribute('type') || '').toLowerCase() === 'password';
        }
        if (!isPassword(box)) return 'not-password';
        if (!visible(box) || (box.closest && box.closest('[aria-hidden="true"],[inert]'))) return 'hidden-password';
        if (both.user && both.user.value && !sameAccount(both.user.value, user)) return 'other-account';
        if (both.user && !both.user.value) put(both.user, user);
        hide(box);
        put(box, password);
        var echoed = !isPassword(box);
        var all = document.querySelectorAll('input, textarea');
        for (var i = 0; i < all.length; i++) {
          var el = all[i], type = String(el.type).toLowerCase();
          if (el === box || type === 'password' || type === 'hidden') continue;
          if (el.value && password && password.length >= 4 && String(el.value).indexOf(password) >= 0) { put(el, ''); echoed = true; }
        }
        if (echoed) { put(box, ''); return 'echoed'; }
        return 'ok';
      }

      // The caret's name box, or else the page's only shown one (two, say a
      // newsletter box beside the sign-in, and nothing is guessed).
      function fillName(user) {
        function named(el) {
          var field = classifyCore(el);
          return !!field && (field.kind === 'username' || field.kind === 'email') &&
            (!el.checkVisibility || el.checkVisibility({ opacityProperty: true, visibilityProperty: true }));
        }
        var box = document.activeElement;
        if (!named(box)) {
          var shown = [].filter.call(document.querySelectorAll('input'), named);
          box = shown.length === 1 ? shown[0] : null;
        }
        if (!box) return false;
        put(box, user);
        return true;
      }

      window.__officeForms = {
        doc: doc,
        unsaved: unsaved,
        fill: function (user, password) {
          var both = pair();
          // A sign-in that asks for the name first (Google, Slack, Microsoft): no
          // password box yet, so the name goes in alone; the list comes back on
          // the password page (copper-linux's fillName).
          if (!both) return fillName(user);
          // A prefix typed to narrow the list, or another account picked before, gives way.
          if (both.user && (!both.user.value || !sameAccount(both.user.value, user))) put(both.user, user);
          hide(both.pass);
          put(both.pass, password);
          return true;
        },
        signIn: signIn,
        submit: function () {
          var both = pair();
          if (!both) return false;
          return submitFrom(both.pass);
        },
        // Fork (otp-submit): the code box's own form, or the button nearest it.
        submitOTP: function () {
          var split = splitOTPFields();
          var box = split ? split[split.length - 1] : otpField();
          if (!box) return false;
          return submitFrom(box);
        },
        otpField: otpField,
        fillOTP: function (code) {
          var split = splitOTPFields();
          if (split) {
            if (String(code).length !== split.length) return false;
            for (var i = 0; i < split.length; i++) { hide(split[i]); put(split[i], String(code).charAt(i)); }
            return true;
          }
          var box = otpField();
          if (!box) return false;
          hide(box);
          put(box, code);
          return true;
        },
        hasOTP: function () { return !!(splitOTPFields() || otpField()); },
        plainOTP: plainOTP,
        caret: function () { caret(); },
        // Whether there is still a sign-in on the page. Asked after a
        // password went out, to tell a sign-in that took from one refused.
        hasPassword: function () { return !!pair(); },
        hasFreshForm: function () { return !!freshForm(); }, // Fork (new-password)
        classify: classify,
        fillValues: fillValues,
        fillFocused: fillFocused,
        fillField: fillField,
        hasFields: hasFields,
        fieldsPresent: fieldsPresent,
        newPasswordInfo: newPasswordInfo, // Fork (new-password)
        fillNewPassword: fillNewPassword
      };

      // What is in the boxes when they are sent. Said every time — a click
      // on "show password" says it too — because the browser only listens
      // once the page has moved on, and keeps the last thing it heard.
      function offer(near) {
        // Fork (new-password): a form that makes a password says the new
        // one — the first box on a change form is the password going away.
        var fresh = freshForm(near && near.nodeType === 1 ? near : null);
        if (fresh) {
          var made = '', again = true;
          for (var i = 0; i < fresh.boxes.length; i++) {
            if (fresh.roles[i] === 'new' && !made) made = fresh.boxes[i].value;
          }
          for (var j = 0; j < fresh.boxes.length; j++) {
            if (fresh.roles[j] === 'confirm' && fresh.boxes[j].value !== made) again = false;
          }
          // Two boxes that disagree are a form about to say so, not a
          // password worth keeping.
          if (made && again) {
            sentFresh = true;
            say({
              kind: 'submit', user: accountOf(fresh), password: made, fresh: true
            });
          }
          return;
        }
        var both = pair();
        if (!both || !both.pass.value) return;
        say({
          kind: 'submit',
          user: both.user ? both.user.value : '',
          password: both.pass.value
        });
      }

      document.addEventListener('submit', function (e) { offer(e.target); }, true);
      document.addEventListener('keydown', function (e) {
        if (e.key !== 'Enter') return;
        var el = document.activeElement;
        if (el && (el.type || '').toLowerCase() === 'password' && freshForm(el)) { offer(el); return; }
        var both = pair();
        if (both && (el === both.pass || el === both.user)) offer(el);
      }, true);
      // Plenty of sign-in buttons aren't in a form and never fire submit.
      document.addEventListener('click', function (e) {
        var el = e.target;
        if (!el || !el.closest) return;
        if (el.closest('button, input[type="submit"], [role="button"]')) {
          setTimeout(function () { offer(el); }, 0);
        }
      }, true);

      // Fork (new-password): a new password was sent, and its form going is
      // the sign that it took — whatever else with a password box follows.
      var sentFresh = false, freshSettling = null;

      var told = false;
      function tell() {
        if (told || !pair()) return;
        told = true;
        say({ kind: 'form' });
      }
      if (document.readyState === 'complete') { tell(); }
      else { window.addEventListener('load', tell); }
      // A form the page builds for itself, a moment after it loads — or the
      // password step of a sign-in that asks for the name first.
      setTimeout(tell, 700);
      setTimeout(tell, 2200);
            // The boxes going away without a new page — a sign-in done in place —
      // is the other way a sign-in shows it took.
      var settling = null;
      // The code page arriving: once when its box appears, at most a few
      // times a second however busy the page is.
      var coded = false, codeLook = null, mutLook = null;
      function lookForCode() {
        if (codeLook) return;
        codeLook = setTimeout(function () {
          codeLook = null;
          var here = plainOTP();
          if (here && !coded) say({ kind: 'otp' });
          coded = here;
        }, 300);
      }
      if (document.readyState === 'complete') { lookForCode(); }
      else { window.addEventListener('load', lookForCode); }
      function onMutations() {
        mutLook = null;
        lookForCode();
        // Fork (uib): the box the list hangs from taken out of the page (a
        // sign-in done in place) fires no focusout; say the caret left it.
        if (anchored && !anchored.isConnected) { anchored = null; caret(); }
        if (sentFresh && !freshSettling && !freshForm()) {
          freshSettling = setTimeout(function () {
            freshSettling = null;
            if (freshForm()) return;
            sentFresh = false;
            say({ kind: 'settled' });
          }, 400);
        }
        if (!told) { tell(); return; }
        if (pair()) return;
        told = false;
        clearTimeout(settling);
        settling = setTimeout(function () {
          if (pair()) return;
          say({ kind: 'settled' });
        }, 400);
      }
      new MutationObserver(function () {
        if (!mutLook) mutLook = setTimeout(onMutations, 150);
      }).observe(document.documentElement, { childList: true, subtree: true });

      // Whether the caret is somewhere on the page that takes typing.
      //
      // The browser gives Tab to its own row of tabs, which is right until you
      // are filling something in: plenty of fields offer a completion you take
      // with Tab, and stealing the key there would make them unusable.
      function editable(el) {
        if (!el) return false;
        var tag = (el.tagName || '').toLowerCase();
        if (tag === 'textarea') return true;
        if (el.isContentEditable === true) return true;
        if (tag !== 'input') return false;
        var kind = (el.type || 'text').toLowerCase();
        return ['text', 'search', 'email', 'url', 'tel', 'password', 'number',
                'date', 'datetime-local', 'month', 'week', 'time'].indexOf(kind) >= 0;
      }

      // Which account the page is already talking about: what is typed in
      // the name box, or — on the second step of a sign-in, where the name
      // is printed above the password box — an address in the text nearby.
      // Copper puts that account first in its list.
      function hint(both) {
        if (!both) return '';
        if (both.user && both.user.value) return both.user.value.trim();
        var scope = both.pass.form || (both.pass.closest && both.pass.closest('form, main, [role=main], section, div')) || document.body;
        for (var i = 0; i < 4 && scope; i++) {
          var text = (scope.innerText || '');
          var m = text.match(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{2,}/);
          if (m) return m[0];
          if (scope === document.body) break;
          scope = scope.parentElement;
        }
        return '';
      }

      // This script runs in every frame. A sign-in served from another site
      // in an iframe (App Store Connect's comes from idmsa.apple.com) speaks
      // for its own boxes; the page around it only says where the frame is.
      var topFrame = window === window.top;

      // Fork (form-origin): which of the page's frames this one is, or is
      // inside — its place among `top.frames`. The page says the same of
      // the frame its caret went into, and only a frame both agree on is
      // believed (Tab.focusFrom). Windows compare across origins.
      function branch() {
        try {
          var w = window;
          while (w.parent !== window.top) w = w.parent;
          for (var i = 0; i < window.top.length; i++) if (window.top[i] === w) return i;
        } catch (ignored) {}
        return -1;
      }
      function frameAt(el) {
        for (var i = 0; i < window.length; i++) if (window[i] === el.contentWindow) return i;
        return -1;
      }

      var anchored = null; // Fork (uib): the box the last spot was taken from
      function caret() {
        var el = document.activeElement;
        var tag = el && (el.tagName || '').toLowerCase();
        if (topFrame && el && el.shadowRoot) {
          // A frame inside a component: the document names the component, its shadow root the frame.
          var deep = el;
          while (deep.shadowRoot && deep.shadowRoot.activeElement) deep = deep.shadowRoot.activeElement;
          var deepTag = (deep.tagName || '').toLowerCase();
          if (deepTag === 'iframe' || deepTag === 'frame') { el = deep; tag = deepTag; }
        }
        if (topFrame && (tag === 'iframe' || tag === 'frame')) {
          var f = el.getBoundingClientRect();
          var cs = window.getComputedStyle(el);
          say({
            kind: 'frame',
            at: frameAt(el),
            rect: {
              x: f.left + el.clientLeft + (parseFloat(cs.paddingLeft) || 0),
              y: f.top + el.clientTop + (parseFloat(cs.paddingTop) || 0),
              w: el.clientWidth, h: el.clientHeight
            }
          });
          return;
        }
        var both = pair();
        var field = classify(el);
        var rect = null;
        if (field && visible(el)) {
          var r = el.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) rect = { x: r.left, y: r.top, w: r.width, h: r.height };
          else field = null;
        }
        if (field && (field.role === 'new' || field.role === 'confirm')) {
          var rules = rulesOf(passwordForm(el)); // Fork (new-password)
          field.rules = rules.rules;
          field.minLength = rules.minLength;
          field.maxLength = rules.maxLength;
        }
        var login = both && el && (el === both.user || el === both.pass);
        anchored = rect ? el : null;
        say({
          kind: 'focus',
          at: topFrame ? -1 : branch(),
          typing: editable(el),
          rect: rect,
          field: field,
          hint: rect && login ? hint(both) : ''
        });
      }

      // The box moves when the page scrolls or the window changes size, and
      // whatever hangs from it has to move too. Once a frame at most — and
      // only while a field actually has the caret, so scrolling a page with
      // nothing focused posts zero IPC messages.
      var moving = false;
      function moved() {
        if (moving || !anchored) return;
        moving = true;
        requestAnimationFrame(function () { moving = false; caret(); });
      }
      window.addEventListener('scroll', moved, { passive: true, capture: true });
      window.addEventListener('resize', moved);

      // Going full screen, announced before it happens rather than after.
      //
      // WebKit puts the video in a window of its own and slides ours away
      // behind it. For a frame or two ours is still on screen, and everything
      // this browser draws is white — which is the pale band across the top of
      // the animation. Knowing a moment early is enough to paint it black.
      function immersed() {
        var on = !!(document.fullscreenElement || document.webkitFullscreenElement);
        say({
          kind: 'fullscreen', on: on
        });
      }
      // The page itself hears an embedded video's full screen too.
      if (topFrame && !window.__officeFormsFullscreen) {
      window.__officeFormsFullscreen = true;
      document.addEventListener('fullscreenchange', immersed, true);
      document.addEventListener('webkitfullscreenchange', immersed, true);

      // The asking, caught before the animation starts — by the page's own
      // side (`early`, below), which says so with an event. A page can fire
      // that event itself, so three seconds later what is true is said again.
      document.addEventListener('copper-fullscreen-soon', function () {
        say({ kind: 'fullscreen', on: true });
        setTimeout(immersed, 3000);
      }, true);
      }

      document.addEventListener('focusin', caret, true);
      document.addEventListener('focusout', function () { setTimeout(caret, 0); }, true);
      document.addEventListener('mouseup', function () { setTimeout(caret, 0); }, true);
      // Announce caret if a field is already focused (autofocus or upgrading from stub).
      if (document.activeElement && document.activeElement !== document.body && document.activeElement !== document.documentElement) {
        caret();
      }
    })();
    """

    /// Lightweight stub injected at document end in every frame instead of the
    /// full 55 KB `script`. Avoids parsing, compiling, and keeping the full
    /// forms classifier + password/OTP/card tables in memory on pages with no
    /// fillable fields. Upgrades on demand the first time a fillable field
    /// exists or receives focus, while keeping fullscreen detection, iframe
    /// frame registration, and trusted-input tracking active in the main frame.
    static let frameStub = """
    (function () {
      if (window.__officeForms || window.__officeFormsStub) return;
      var topFrame = window === window.top;
      var doc = Math.random().toString(36).slice(2) + Date.now().toString(36);
      window.__officeFormsStub = { doc: doc };
      function say(message) {
        message.doc = doc;
        window.webkit.messageHandlers.officeForms.postMessage(message);
      }
      if (topFrame) {
        window.__officeFormsFullscreen = true;
        function immersed() {
          say({ kind: 'fullscreen', on: !!(document.fullscreenElement || document.webkitFullscreenElement) });
        }
        document.addEventListener('fullscreenchange', immersed, true);
        document.addEventListener('webkitfullscreenchange', immersed, true);
        document.addEventListener('copper-fullscreen-soon', function () {
          say({ kind: 'fullscreen', on: true });
          setTimeout(immersed, 3000);
        }, true);
      }
      var fields = 'input:not([type=hidden]):not([type=button]):not([type=submit]):not([type=reset])' +
        ':not([type=image]):not([type=checkbox]):not([type=radio]),select,textarea,[contenteditable]';
      var asked = false, look = null, watch = null;
      function want() {
        if (asked) return;
        asked = true;
        if (watch) watch.disconnect();
        document.removeEventListener('focusin', want, true);
        say({ kind: 'forms' });
      }
      function check() {
        look = null;
        if (document.querySelector(fields)) want();
      }
      document.addEventListener('focusin', want, true);
      if (document.querySelector(fields)) {
        want();
      } else {
        if (!topFrame) say({ kind: 'hello' });
        watch = new MutationObserver(function () { if (!look) look = setTimeout(check, 400); });
        watch.observe(document.documentElement, { childList: true, subtree: true });
      }
    })();
    """

    /// Fork (agent-world): the one part of the forms script that has to live
    /// in the page's own world — `requestFullscreen` is the page's to call,
    /// and only a patch there sees it asked. It says so with an event the
    /// forms script hears; nothing of Copper's is reachable from here.
    static let early = """
    (function () {
      ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen']
        .forEach(function (name) {
          var was = Element.prototype[name];
          if (!was) return;
          Element.prototype[name] = function () {
            try { document.dispatchEvent(new Event('copper-fullscreen-soon')); } catch (ignored) {}
            return was.apply(this, arguments);
          };
        });
    })();
    """
}
