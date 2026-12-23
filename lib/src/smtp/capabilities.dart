import 'package:meta/meta.dart';

final _whitespace = RegExp(r'\s+');

@visibleForTesting
Capabilities capabilitiesForTesting({
  bool startTls = false,
  bool smtpUtf8 = false,
  bool authPlain = true,
  bool authLogin = false,
  bool authXoauth2 = false,
  bool chunking = false,
  bool binaryMime = false,
  List<String> all = const <String>[],
}) {
  return Capabilities._values(
    startTls,
    smtpUtf8,
    authPlain,
    authLogin,
    authXoauth2,
    chunking,
    binaryMime,
    all,
  );
}

class Capabilities {
  final bool startTls;
  final bool smtpUtf8;
  final bool authPlain;
  final bool authLogin;
  final bool authXoauth2;
  final bool chunking;
  final bool binaryMime;
  final List<String> all;

  const Capabilities()
    : startTls = false,
      smtpUtf8 = false,
      authPlain = true,
      authLogin = false,
      authXoauth2 = false,
      chunking = false,
      binaryMime = false,
      all = const <String>[];

  const Capabilities._values(
    this.startTls,
    this.smtpUtf8,
    this.authPlain,
    this.authLogin,
    this.authXoauth2,
    this.chunking,
    this.binaryMime,
    this.all,
  );

  /// Returns a copy where [smtpUtf8] and [binaryMime] are only enabled if they
  /// are supported by the server and requested by the arguments.
  Capabilities restrict({bool smtpUtf8 = true, bool binaryMime = true}) => Capabilities._values(
    startTls,
    this.smtpUtf8 && smtpUtf8,
    authPlain,
    authLogin,
    authXoauth2,
    chunking,
    this.binaryMime && binaryMime,
    all,
  );

  factory Capabilities.fromResponse(Iterable<String> ehloMessage) {
    final capabilities = List<String>.unmodifiable(ehloMessage.map((m) => m.toUpperCase()));

    var startTls = false;
    var smtpUtf8 = false;
    var plain = false;
    var login = false;
    var xoauth2 = false;
    var chunking = false;
    var binaryMime = false;

    for (var cap in capabilities) {
      // rfc5321 4.1.1.1: every line is a keyword followed by parameters. The
      // first line is the domain of the server, which could contain keywords.
      final words = cap.trim().split(_whitespace);
      switch (words.first) {
        case 'STARTTLS':
          startTls = true;
        case 'SMTPUTF8':
          smtpUtf8 = true;
        case 'AUTH':
          // Some servers send more than one AUTH line.
          plain |= words.contains('PLAIN');
          login |= words.contains('LOGIN');
          xoauth2 |= words.contains('XOAUTH2');
        case 'CHUNKING':
          chunking = true;
        case 'BINARYMIME':
          binaryMime = true;
      }
    }

    // rfc3030 3: BINARYMIME may only be used together with CHUNKING (BDAT).
    return Capabilities._values(
      startTls,
      smtpUtf8,
      plain,
      login,
      xoauth2,
      chunking,
      binaryMime && chunking,
      capabilities,
    );
  }
}
