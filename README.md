# Mail and tasks for iPhone

A SwiftUI app that signs in to mail accounts over IMAP (Outlook through Microsoft's own sign-in page), sorts mail by category, clears out promotions, and turns bills and deadlines into tasks. There is no server: mail goes straight between the phone and the mail provider, and passwords stay in the Keychain.

- `MailCore/`: the mail protocol, email decoding, categories and task finding, with tests (`swift test --package-path MailCore`).
- `App/`: the screens and storage.
- `project.yml`: the Xcode project, made with `xcodegen generate`.

Every push runs the tests, builds an unsigned `MailTasks.ipa`, and takes simulator screenshots with made-up data. The run's downloads are `MailTasks` (the .ipa) and `screens`. Sign the .ipa with your own Apple ID when you install it, for example with Sideloadly.

Never commit mail passwords, certificates or provisioning profiles.
