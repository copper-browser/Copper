import Foundation
import Testing
@testable import Search

// Suggest strong password (Fork/Credentials/StrongPassword.swift): what a site's
// passwordrules say, and that every password made keeps them.

private func classes(_ password: String) -> Int {
    [PasswordRules.lower, PasswordRules.upper, PasswordRules.digit, PasswordRules.special]
        .filter { !Set(password).isDisjoint(with: $0) }.count
}

@Test func strongPasswordsKeepTheirRules() {
    // No rules: every class, no long runs, only the default pool.
    for _ in 0..<500 {
        let password = StrongPassword.generate()
        #expect(password.count == 20)
        #expect(classes(password) == 4)
        #expect(StrongPassword.longestRun(password) <= 2)
        #expect(Set(password).isSubset(of: PasswordRules.lower.union(PasswordRules.upper)
            .union(PasswordRules.digit).union(PasswordRules.defaultSymbols)))
    }
    // The box's own lengths win (UKG: 15–64, maxlength 65 on the box).
    #expect(StrongPassword.generate(rules: PasswordRules(maxLength: 12)).count == 12)
    #expect(StrongPassword.generate(rules: PasswordRules(minLength: 32)).count == 32)
    #expect(StrongPassword.generate(rules: PasswordRules(minLength: 15, maxLength: 65)).count == 20)

    // passwordrules are read, and kept.
    let rules = PasswordRules(passwordrules: "required: upper; required: lower; required: digit; required: [-().&@?'#,/\"+]; max-consecutive: 2; minlength: 12; maxlength: 16;")
    #expect(rules.minLength == 12)
    #expect(rules.maxLength == 16)
    #expect(rules.maxConsecutive == 2)
    #expect(rules.required.count == 4)
    #expect(rules.required[3] == Set("-().&@?'#,/\"+"))
    for _ in 0..<300 {
        let password = StrongPassword.generate(rules: rules)
        #expect(password.count == 16)
        #expect(!Set(password).isDisjoint(with: rules.required[3]))
        #expect(StrongPassword.longestRun(password) <= 2)
    }

    // allowed narrows the pool.
    let narrow = PasswordRules(passwordrules: "allowed: lower, digit; required: digit; maxlength: 10")
    for _ in 0..<200 {
        let password = StrongPassword.generate(rules: narrow)
        #expect(password.count == 10)
        #expect(Set(password).isSubset(of: PasswordRules.lower.union(PasswordRules.digit)))
        #expect(!Set(password).isDisjoint(with: PasswordRules.digit))
    }
}

@Test func bracketSetsAndTheUsernameStayRight() {
    // Brackets keep their literal bracket and dash; junk never loops.
    #expect(PasswordRules.characters(in: "[]-]") == Set("]-"))
    #expect(PasswordRules.characters(in: "upper, [_]") == PasswordRules.upper.union(["_"]))
    #expect(PasswordRules.characters(in: "] ,, nonsense") == [])
    // A tiny pool makes "abc" likely by chance; it must still never appear.
    let tiny = PasswordRules(passwordrules: "allowed: [abc]; maxlength: 12; max-consecutive: 12")
    for _ in 0..<300 {
        #expect(!StrongPassword.generate(rules: tiny, avoiding: ["abc"]).contains("abc"))
    }
}
