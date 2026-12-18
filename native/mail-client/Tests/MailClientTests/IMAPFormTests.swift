import MailDomain
import Testing

@Test func imapServersFollowTheAddressUntilEdited() throws {
  var form = IMAPForm()
  form.password = "secret"
  form.enter(address: "Mara@seznam.cz")
  #expect(form.foundDomain == "seznam.cz" && !form.startTLS && form.lookup == nil)
  #expect(try #require(form.setup).host == "imap.seznam.cz")

  form.enter(address: "mara@icloud.com")
  let apple = try #require(form.setup)
  #expect(apple.username == "mara" && apple.smtpUsername == "mara@icloud.com")
  #expect(apple.smtpPort == 587 && apple.startTLS)

  form.edit(\.host, "mail.novak.cz")
  #expect(form.foundDomain == nil)
  form.enter(address: "mara@gmx.com")
  #expect(form.setup?.host == "mail.novak.cz")
}

@Test func discoveredServersOnlyFillTheDomainStillAsked() {
  var form = IMAPForm()
  form.password = "secret"
  form.enter(address: "mara@novak.cz")
  #expect(form.lookup == "novak.cz" && form.setup == nil)
  form.enter(address: "mara@other.example")
  form.discovered(
    "novak.cz", host: "imap.novak.cz", port: 993, smtpHost: "smtp.novak.cz", smtpPort: 465,
    implicitTLS: true)
  #expect(form.servers.host.isEmpty)
  form.discovered(
    "other.example", host: "imap.other.example", port: 993, smtpHost: "smtp.other.example",
    smtpPort: 2465, implicitTLS: true)
  #expect(form.setup?.startTLS == false && form.foundDomain == "other.example")
}

@Test(arguments: ["0", "65536", "", "x"]) func malformedPortsStayIncomplete(port: String) {
  var form = IMAPForm()
  form.password = "secret"
  form.enter(address: "mara@gmx.com")
  form.edit(\.port, port)
  #expect(form.setup == nil)
}

@Test(arguments: [(465, false), (587, true)])
func submissionSecurityFollowsItsPort(port: Int, startTLS: Bool) {
  var form = IMAPForm()
  form.password = "secret"
  form.enter(address: "mara@novak.cz")
  form.discovered(
    "novak.cz", host: "imap.novak.cz", port: 993, smtpHost: "smtp.novak.cz", smtpPort: port,
    implicitTLS: false)
  #expect(form.setup?.startTLS == startTLS)
}

@Test func anEditedServerDiscardsALateAnswerAndKeepsTheFoundDomain() {
  var form = IMAPForm()
  form.enter(address: "mara@novak.cz")
  form.edit(\.host, "mail.novak.cz")
  form.discovered(
    "novak.cz", host: "imap.novak.cz", port: 993, smtpHost: "smtp.novak.cz", smtpPort: 465,
    implicitTLS: true)
  #expect(form.servers.host == "mail.novak.cz")

  form = IMAPForm()
  form.enter(address: "mara@gmx.com")
  form.edit(\.host, "x")
  form.edit(\.host, "imap.gmx.com")
  form.enter(address: "mara@novak.cz")
  #expect(form.foundDomain == "gmx.com")
}

@Test(arguments: ["m\u{E1}ra@novak.cz", "a..b@gmx.com", "mara@@gmx.com", "mara"])
func unsendableAddressesStayIncomplete(address: String) {
  var form = IMAPForm(icloud: true)
  form.password = "secret"
  form.enter(address: address)
  #expect(form.setup == nil && form.lookup == nil)
}

@Test func iCloudKeepsItsServersForACustomDomain() throws {
  var form = IMAPForm(icloud: true)
  form.password = "secret"
  form.enter(address: "mara@novak.cz")
  let setup = try #require(form.setup)
  #expect(setup.host == "imap.mail.me.com" && setup.username == "mara")
  #expect(setup.smtpUsername == "mara@novak.cz" && form.lookup == nil)
}
