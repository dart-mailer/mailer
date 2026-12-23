## 8.0.0
* Breaking: Reject line breaks and other control characters in the subject, custom headers, display
  names and attachment names (#284, #296).
  Previously they were encoded, and mail clients showed them as part of the value.
  - `send` throws a `SmtpMessageValidationException` with the problem code `INVALID_HEADER`.
  - `Address.sanitizedName` throws a `FormatException`.
  - Tabs and folded values (CRLF followed by a space or tab) are still allowed.
  - To upgrade, remove line breaks from values which you don't control, e.g.
    `message.subject = subject.replaceAll(RegExp(r'[\r\n]+'), ' ').trim()`.
* Require Dart 3.7.2 (#299).
  Versions since 7.2.0 could already not be installed with an older SDK, because of `punycoder`.

## 7.4.0
* Sending:
  - Throw if an attachment can't be read (#286).
    Previously the message was sent with an empty or truncated attachment, and `send` reported success.
  - Don't throw if the server has accepted the message and only closing the connection fails (#285).
    Callers which retried sent the message twice. The response of the server is also no longer hidden
    if it rejects a message and closes the connection.
  - Apply `timeout` to the TLS handshake and to sending the message data (#294).
    Previously a stalled server could block `send` forever. The timeout applies to every 64 KiB, not to
    the whole message.
  - Add the parameter `allowRejectedRecipients` to `send` and `PersistentConnection.send` (#297).
    If set, the message is sent even if the server rejects some recipients, and
    `SendReport.rejectedRecipients` contains the rejected ones. The default is `false`.
  - Add a `Message-ID` header, unless `headers` contains one (#295).
* `PersistentConnection`:
  - Reconnect if the server has closed the idle connection (#298).
  - Throw if `send` is called after `close`, instead of opening a new connection which is never closed.
    `close` can be called more than once (#291).
* Authentication and server responses (#287):
  - Send credentials as UTF-8 with `AUTH LOGIN`, like with `AUTH PLAIN`. Previously they were sent as
    Latin-1, and other characters threw an `ArgumentError`.
  - Accept responses which are not valid UTF-8.
  - Only read capabilities from keywords, not from the domain of the server, and use all `AUTH` lines.
* Add `SmtpClientCommunicationException.responseCode` (#298).
* Report a missing `from` as `FROM_ADDRESS` instead of throwing a `TypeError` (#288).
* `parseMailboxes`: Fix quoted local parts (`"john doe"@example.com`), names which are only partially
  quoted, and empty addresses after a trailing comma (#289).
* Performance: Encode attachments about 14 times faster, and don't read them into memory if the
  connection is slow (#286).
* Security / Hardening:
  - `StrictAddressValidator` rejects control characters, and line breaks which are not folding
    whitespace (#289). Sending was not affected.
  - Use random MIME boundaries. They were predictable, which only matters with `useBinaryMime` (#290).
  - Replace control characters when logging validation problems (#288).
  - Document the risks of `allowInsecure` and `ignoreBadCertificate`, and add a security policy (#293).
* Don't include screenshots and RFCs in the package (#293).

## 7.3.1
* Security / Hardening:
  - Quote display names containing any RFC 5322 special character (`< > ( ) [ ] : ; @ \ , . "`),
    preventing header confusion when a display name contains an address or group syntax (#282).
    Thanks https://github.com/amalsaidov for reporting and providing the initial fix.
  - Do not include surrounding quotes or backslash escapes inside RFC 2047 base64-encoded display names.
  - Reject unquoted `<`, `>`, `"` or trailing `\` in header addresses when wrapped in `<...>` with a display name.
  - Fix `isPrintableRegExp` accepting control characters (such as CR/LF) before unpaired UTF-16 low surrogates,
    which could bypass header base64 encoding when `SMTPUTF8` is active.
* Omit empty display names (`''`) when rendering address headers.

## 7.3.0
* Only use SMTPUTF8 if the message requires it, i.e. an address has a non-ASCII local part (#279).
  Previously SMTPUTF8 was used whenever the server offered it, and headers were sent as raw UTF-8.
  Relays then bounced the message if the next hop didn't support SMTPUTF8.
  Headers are now encoded (rfc2047) instead.
* Convert domains of envelope addresses (`MAIL FROM`, `RCPT TO`) to punycode, like in the headers.
* BINARYMIME is now opt-in (`SmtpServer(..., useBinaryMime: true)`).
  Previously it was used whenever the server offered it, which could lead to bounces if a relay
  could not forward the binary message, or to broken DKIM signatures if a relay converted it.
  See the README before enabling it.

## 7.2.2
* Hardening: Only use BINARYMIME if the server also supports CHUNKING (rfc3030).
  Previously binary content could be sent with `DATA`, where a line with a single `.` ends the message.
* Send `BODY=BINARYMIME` on `MAIL FROM` when sending binary content.

## 7.2.1
* Security: Fix SMTP command and MIME header injection (GHSA-j9fr-mx5c-8w5v).
  - Reject control characters in SMTP commands and `<`, `>`, spaces in unquoted envelope addresses.
  - Validate `ccRecipients` and `bccRecipients` (new problem codes `CC_ADDRESS` and `BCC_ADDRESS`).
  - `PersistentConnection.send` now validates messages and throws `SmtpMessageValidationException`.
  - Reject invalid header names and control characters in address headers.
  - Escape quotes and backslashes in quoted header parameters and display names.
* Security: Limit SMTP server responses (GHSA-8jpq-5wmr-fpqm).
  - Response lines are limited to 8192 characters, responses to 100 lines and 64 KiB.
  - `timeout` now applies to the whole response instead of every line.
* `PersistentConnection` sends messages one after another and reconnects after a failed send.
* Accept server responses consisting only of a response code.
  Thanks https://github.com/bsutton for reporting and providing the initial fix.

## 7.2.0
* Upgrade `punycoder` to v0.3.0.
* Refactor IDNA module to use `domainToAscii` and `domainToUnicode` from `punycoder`.
* Refactor `Address.encodedAddress` to use `emailToAscii` from `punycoder`.
* Maintain `IdnaException` for backward compatibility by wrapping `punycoder`'s `FormatException`.

## 7.1.0
* allow mime 2.0.0 and intl up to 0.21.0
  Thanks https://github.com/karelklic

## 7.0.0
* Major Refactoring: Simplified library structure and standardized exports.
  - Renamed internal `IR` classes to `Mime`.
  - Moved files into `core`, `mime`, and `smtp` directories.
  - Standardized on relative imports within the package.
  - Moved to community repository (github.com/dart-mailer/mailer)
* Feature: Added support for RFC 3030 (CHUNKING and BINARYMIME).
* Feature: Implemented Custom Address Validation API.
  - Added `PracticalAddressValidator` (recommended for input validation).
  - Added `StrictAddressValidator` (RFC 5322 compliance).
  - Added `PermissiveAddressValidator` and `SimpleAddressValidator`.
* Feature: Correct IDNA encoding for domains.
  - Proper NFC Unicode normalization using `unorm_dart`.
  - Case folding and label validation (RFC 5890).
* Breaking: Removed `lib/src/core/entities.dart`. Import `package:mailer/mailer.dart` instead.
* Update: Bumped SDK constraint to Dart 3.

## 6.6.0
* Add Amazon simple Email Service stmp server
  Thanks https://github.com/karelklic

## 6.5.0
* Add brevo stmp server
  Thanks https://github.com/FBanitz

## 6.4.1
* Fix dependency range for intl library.  
  Thanks https://github.com/isoos and https://github.com/mnordine

## 6.4.0
* Switch to `^0.17` instead of range for the intl dependency.  
  Thanks https://github.com/mnordine

## 6.3.0
* Allow mime 2.*

## 6.2.0
* Limit base64 encoded lines to 76 characters.
  Thanks https://github.com/isoos

## 6.1.2
* Fix error code if recipients mail address is empty.  
  Thanks https://github.com/amugofjava

## 6.1.1
* Close connections in finally block  
  Thanks https://github.com/darkstarx

## 6.1.0
* Add auth plain  
  Thanks https://github.com/michep
* Allow `intl 0.19.0` as dependency

## 6.0.1
* Fix yahoo definition  
  Thanks https://github.com/schneiti 

## 6.0.0
* Allow `intl 0.18` as dependency
* Major version upgrade because `mail_sender.dart` no longer exposes `mailSendTasks`.
* Switch from `pedantic` to `lints`

## 5.3.0
* add possibility to add custom header to attachments  
  Thanks https://github.com/dsyrstad

## 5.2.0
* fix non-ascii attachment name  
  Thanks https://github.com/holyens

## 5.1.1
* Specify locale for date headers  
  Thanks https://github.com/michael-spf for the bug report

## 5.1.0
* Include the SMTP error code in the authentication failure exception  
  Thanks: https://github.com/jonasfj
* Add support for parsing a list of rfc5322 mailbox-formatted addresses  
  Thanks: https://github.com/dsyrstad

## 5.0.2
* Fix Null error when closing smtp connection  
  Thanks: https://github.com/hpoul

## 5.0.1
* Fix null-safety migration bug with bad type cast.

## 5.0.0
* minor interface changes.  Some are now const / final objects.
* added a lot of tests
* names of addresses may contain unicode characters now  
  still no punycode support!

## 4.0.0
* null safety and cleanups  
  Thanks: https://github.com/bsutton
  
## 3.3.0
* add sendgrid smtp server  
  Thanks: https://github.com/rohanthacker

## 3.2.1
* Fix compile time bug. 😳

## 3.2.0
* The generation of the mailbox address is done via `Address.toString()`, so application can override it to provide its own sanitization, if necessary.

## 3.1.0
* Improve gmail integration utilities.
* Discourage use of username/password authentication through deprecation.

## 3.0.4
* fix null pointer when server doesn't support EHLO (#121)

## 3.0.3
* fix splitting of text for base64 conversion.

## 3.0.2
* some (dart) file operations changed the return type from `List<int>` to `Uint8List`
  Implemented the proposed fixes from: https://groups.google.com/forum/#!topic/flutter-announce/LTe4SYU8-0Q

## 3.0.1
* allow older pedantic version to make mailer compatible with flutter.

## 3.0.0
* NO BUGFIXES.  There is no *need* to update!
* remove dart 1 compatible code.  mailer does require dart 2.2.2 or higer now.
* remove `catchExceptions` flag.  mailer now always throws.
* change return value of `send` from `List<SendReport>` to `SendReport`
* add persistent connection (idea from https://github.com/jodinathan)
* add xoauth2 authentication method (see examples)

## 2.5.1
* assign `catchExceptions` if null 

## 2.5.0
* export exceptions.

## 2.4.0
* add `catchExceptions` flag to `send` command.  (issue #90)

## 2.3.0
* add timeout option.  (https://github.com/pjkroll)
* add `catchExceptions` flag (currently true, but default will change to false)
  improve exceptions.
* remove username from authentication failure exception (see issue #79)

## 2.2.1
* fix regular expression which is used to validate the name of an email address. 

## 2.2.0
* add qq smtp server definition

## 2.1.2
* improve exception when server response does not match.

## 2.1.1
* if a header value is `null` send empty string instead.
* if mime library fails to identify content use `text/plain` and `application/octet-stream`  
  as defaults.
* mention mailer2 and mailer3 in README

## 2.1.0
* provide smtp_servers in smtp_server.dart

## 2.0.2
* added smtp configuration for mailgun.org

## >1.1.4 \<2.0.2
Please see README and commits.

## 1.1.4
* Remove extra trailing `\r\n` from messages as some servers may interpret it as an empty
 command and send back an error code after success code

## 1.1.3
* Fix occasional issue with completer already completed. Due to an error with SMTP server
closing connection after sending the email.

## 1.1.2
* Fix new lines sent to server to be proper `\r\n` format

## 1.1.1
* loosen crypto dependency to '>=0.9.0 <3.0.0' as suggested in the
    [crypto changelog](https://github.com/dart-lang/crypto/blob/master/CHANGELOG.md#200)

## 1.1.0
* merge crypto util fix and update example
* upgrade unittest to test and move it to dev_dependencies
* added OpenMailBoxSmtpOptions
* improve address parsing and sanitization (from hoylen)
* cleanup chunkEncodedBytes and associated test
* update example to allow CC and BCC

## 1.0.1
* add simple example/send_gmail.data
* fix pubspec to pull crypto 0.9.0

## 1.0.0 - Oct 4, 2015
* initial release
