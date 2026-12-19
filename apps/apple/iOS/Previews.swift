#if PILOT_TESTING
  import SwiftUI

  // The Inbox shows the mail that the project was generated with. See `--mobile-fixtures`.
  #Preview("Inbox") { MobileWindow() }
  #Preview("Sign In") { MobileAccount.fixture("signin") }
  #Preview("Connect") { MobileAccount.fixture("connect") }
  #Preview("Settings") { MobileAccount.fixture("settings") }
#endif
