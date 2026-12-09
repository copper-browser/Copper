import Foundation
import Testing
@testable import Search

// Settings › Passwords › Import and export (Fork/Credentials/PasswordCSV.swift):
// what a file must look like before anything is saved, what the import says,
// and that an export is a file the import — and other managers — take back.

/// Safari's own export as the Passwords app writes it: a byte-order mark,
/// CRLF, a quoted comma, a doubled quote, a newline inside a note, a code,
/// and two rows that can't be kept (no password; no site). Move in's Safari
/// and Chrome export paths read through these same calls.
private let safariPasswordsExport = "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\r\n"
    + "example.com (a@example.com),https://example.com/login,a@example.com,\"p,ss\"\"word\",\"line one\r\nline two\",otpauth://totp/x?secret=ABC\r\n"
    + "www.example.org,https://www.example.org/,bob,hunter2,,\r\n"
    + "nopass.example.com,https://nopass.example.com/,carol,,,\r\n"
    + "no site,,dave,secret,,\r\n"

@Test func everyKnownExportHeaderIsReadAndBadFilesSayWhatIsWrong() {
    do { // exportsFromEveryManagerPassTheHeaderCheck
        let headers = [
            "name,url,username,password,note",                                   // Chrome and Copper
            "Title,URL,Username,Password,Notes,OTPAuth",                          // Safari, Apple Passwords
            "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes",   // a password manager
            "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp", // another
            "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\"", // another browser
            "url,username,password,totp,extra,name,grouping,fav",                 // another manager
        ]
        for header in headers {
            #expect(PasswordCSV.problem(with: header + "\nhttps://a.test,me,pw\n") == nil, "\(header)")
        }
    }

    do { // csvHeaderVariantsOfEveryKnownExport
        let headers: [(String, Bool)] = [
            ("name,url,username,password,note", true),                                       // Chrome's (and Copper's export)
            ("Title,URL,Username,Password,Notes,OTPAuth", true),                             // Safari's and Apple Passwords'
            ("Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes", true),       // a password manager's
            ("folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp", true),
            ("\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\"", true),
            ("Title,Web Site,User Name,Password", true),
            ("Title,Web Address,Email Address,Password", true),
            ("site,secret", false),
        ]
        for (header, understood) in headers {
            let columns = PasswordCSV.columns(PasswordCSV.parse(header).first ?? [])
            #expect((columns != nil) == understood, "\(header)")
        }
    }

    do { // safariChromeAndApplePasswordsHeadersMap
        let safari = PasswordCSV.columns(["Title", "URL", "Username", "Password", "Notes", "OTPAuth"])
        #expect(safari == PasswordCSV.Columns(url: 1, user: 2, password: 3, otp: 5, notes: 4))
        let chrome = PasswordCSV.columns(["name", "url", "username", "password", "note"])
        #expect(chrome == PasswordCSV.Columns(url: 1, user: 2, password: 3, otp: nil, notes: 4))
        let manager = PasswordCSV.columns(["folder", "name", "login_uri", "login_username", "login_password", "login_totp"])
        #expect(manager == PasswordCSV.Columns(url: 2, user: 3, password: 4, otp: 5, notes: nil))
        // Spaces and case in a header don't matter; a missing column does.
        #expect(PasswordCSV.columns([" Web Site ", "User Name", "PASSWORD"]) == PasswordCSV.Columns(url: 0, user: 1, password: 2, otp: nil, notes: nil))
        #expect(PasswordCSV.columns(["Title", "URL", "Username"]) == nil)
    }

    do { // badFilesSayWhatIsWrongAndWhatToDo
        #expect(PasswordCSV.problem(with: "") == "That file is empty")
        #expect(PasswordCSV.problem(with: "   \n\n") == "That file is empty")
        #expect(PasswordCSV.problem(with: "just some notes\nmore words")?.hasPrefix("That isn't a passwords CSV") == true)
        #expect(PasswordCSV.problem(with: "name,url,username\nx,https://a.test,me") == "That CSV has no password column — export it again as a passwords CSV")
        #expect(PasswordCSV.problem(with: "name,email,phone\nx,y,z") == "That CSV has no website or password column — export it again as a passwords CSV")
        #expect(PasswordCSV.problem(with: "a,b\n1,2") == "That CSV has no website, username or password column — export it again as a passwords CSV")
    }
}

@Test func theParserReadsQuotesLineEndingsBOMAndEncodingsIncludingSafarisExport() throws {
    do { // parseReadsQuotesNewlinesAndLineEndings
        let rows = PasswordCSV.parse("a,\"b\nc\",\"d \"\"e\"\"\"\r\nx,y,z\r\n\r\nlast,row,here")
        #expect(rows == [["a", "b\nc", "d \"e\""], ["x", "y", "z"], ["last", "row", "here"]])
        #expect(PasswordCSV.parse("") == [])
    }

    do { // firstRecordReadsQuotesAndStopsAtTheLine
        #expect(PasswordCSV.firstRecord("a,\"b,c\",\"d \"\"e\"\"\"\nx,y") == ["a", "b,c", "d \"e\""])
        #expect(PasswordCSV.firstRecord("\"multi\nline\",b\nnext") == ["multi\nline", "b"])
        #expect(PasswordCSV.firstRecord("one column only") == nil)
    }

    do { // textComesOutOfTheEncodingsExportsUse
        #expect(PasswordCSV.text(of: Data("\u{FEFF}url,username,password".utf8)) == "url,username,password")
        let utf16 = "url,username,password".data(using: .utf16)!
        #expect(PasswordCSV.text(of: utf16) == "url,username,password")
        #expect(PasswordCSV.text(of: Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x08])) == nil) // a zip is not text
        #expect(PasswordCSV.text(of: Data()) == "")
    }

    do { // csvSafariExportReadsAsMoveInNeedsIt
        let summary = PasswordCSV.summary(safariPasswordsExport)
        #expect(summary == PasswordCSV.Summary(logins: 2, skipped: 2, withCodes: 1, withNotes: 1, understood: true))
        #expect(PasswordCSV.accounts(safariPasswordsExport) == ["example.com\u{1}a@example.com", "example.org\u{1}bob"])
        let rows = PasswordCSV.parse(safariPasswordsExport)
        #expect(rows.count == 5)
        #expect(rows[0].first == "Title") // the mark is gone
        #expect(rows[1][3] == "p,ss\"word")
        #expect(rows[1][4] == "line one\r\nline two")
        let plain = try #require(PasswordCSV.canonical(safariPasswordsExport))
        #expect(PasswordCSV.parse(plain) == [["url", "username", "password"],
                                             ["https://example.com/login", "a@example.com", "p,ss\"word"],
                                             ["https://www.example.org/", "bob", "hunter2"]])
        #expect(PasswordCSV.problem(with: safariPasswordsExport) == nil)
        // A line of empty fields is not a row to skip.
        #expect(PasswordCSV.parse("url,username,password\n,,\nhttps://a.test,me,pw\n").count == 2)
    }
}

@Test func canonicalAndExportRoundTrip() throws {
    do { // canonicalRewritesAnyHeaderToTheOneTheVaultReads
        let safari = "Title,URL,Username,Password,Notes,OTPAuth\r\n"
            + "Example,https://example.com/login,ada,\"pa,ss\",\"a note\",otpauth://totp/x?secret=AB\r\n"
            + "No site,,bob,secret,,\r\n"
            + "No password,https://b.test,carol,,,\r\n"
            + "\r\n"
        let plain = try #require(PasswordCSV.canonical(safari))
        #expect(plain == "url,username,password\nhttps://example.com/login,ada,\"pa,ss\"\n")
        let summary = PasswordCSV.summary(safari)
        #expect(summary == PasswordCSV.Summary(logins: 1, skipped: 2, withCodes: 1, withNotes: 1, understood: true))
        // What canonical writes, the header check takes.
        #expect(PasswordCSV.problem(with: plain) == nil)
        #expect(PasswordCSV.canonical("just,some\nwords,here") == nil)
        #expect(PasswordCSV.summary("just,some\nwords,here").understood == false)
    }

    do { // exportQuotesWhatNeedsIt
        let csv = PasswordCSV.csv([
            Login(host: "a.test", user: "me", password: "plain", used: nil),
            Login(host: "b.test", user: "you", password: "has,comma \"and quotes\"\nand a line", used: nil),
        ])
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.first == "name,url,username,password,note")
        #expect(lines[1] == "a.test,https://a.test/,me,plain,")
        #expect(csv.contains("\"has,comma \"\"and quotes\"\"\nand a line\""))
        // What Copper writes, Copper's own check takes back.
        #expect(PasswordCSV.problem(with: csv) == nil)
        #expect(PasswordCSV.firstRecord(csv) == ["name", "url", "username", "password", "note"])
    }
}

@Test func importAndExportSentences() {
    do { // importSentences
        #expect(PasswordCSV.Outcome(kept: 3, skipped: 0).sentence == "3 passwords imported")
        #expect(PasswordCSV.Outcome(kept: 1, skipped: 0).sentence == "1 password imported")
        #expect(PasswordCSV.Outcome(kept: 2, skipped: 1).sentence == "2 passwords imported, 1 skipped (no site or no password)")
        #expect(PasswordCSV.Outcome(kept: 0, skipped: 0).sentence == "That file has no passwords in it")
        #expect(PasswordCSV.Outcome(kept: 0, skipped: 4).sentence == "Nothing imported — none of its 4 rows has both a site and a password")
        #expect(PasswordCSV.Outcome(kept: 0, skipped: 1).sentence == "Nothing imported — its one row has no site or no password")
        #expect(PasswordCSV.Outcome(refused: "That file is empty").sentence == "That file is empty")
    }

    do { // importSentenceSaysCodesStayBehind
        #expect(PasswordCSV.Outcome(kept: 3, skipped: 0, codes: 2).sentence == "3 passwords imported, with 2 two-step codes")
        #expect(PasswordCSV.Outcome(kept: 1, skipped: 1, codes: 1).sentence == "1 password imported, 1 skipped (no site or no password), with 1 two-step code")
    }

    do { // exportSentence
        #expect(PasswordCSV.exportSentence(1, refused: 0, file: "x.csv") == "1 password exported to x.csv")
        #expect(PasswordCSV.exportSentence(5, refused: 2, file: "x.csv") == "5 passwords exported to x.csv — 2 the keychain wouldn't give up")
    }
}
