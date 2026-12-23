import '../core/address.dart';
import '../core/address_validator.dart';
import '../core/message.dart';
import '../core/problem.dart';
import '../mime/mime.dart';
import '../utils.dart';
import 'smtp_path.dart';

bool _printableCharsOnly(String s) {
  return isPrintableRegExp.hasMatch(s);
}

/// Returns null if [address] is neither an [Address] nor a String.
Address? _toAddress(dynamic address) => switch (address) {
  Address() => address,
  String() => Address(address),
  _ => null,
};

bool _validAddress(
  Address? address,
  AddressValidator? validator, {
  bool isEnvelope = false,
  bool allowNull = false,
}) {
  if (address == null) return false;

  if (isEnvelope &&
      !(allowNull && address.mailAddress.isEmpty) &&
      !isSafeSmtpMailbox(address.mailAddress)) {
    return false;
  }

  if (validator != null) {
    return validator.validate(address);
  }

  return _validMailAddress(address.mailAddress);
}

bool _validMailAddress(String ma) {
  var split = ma.split('@');
  return split.length == 2 && split.every((part) => part.isNotEmpty && _printableCharsOnly(part));
}

List<Problem> validate(Message message) {
  var res = <Problem>[];

  void validate(bool isValid, String code, String msg) {
    if (!isValid) {
      res.add(Problem(code, msg));
    }
  }

  final from = _toAddress(message.from);
  final envelopeFrom = message.envelopeFrom ?? from?.mailAddress;
  validate(
    _validAddress(_toAddress(envelopeFrom), message.validator, isEnvelope: true, allowNull: true),
    'ENV_FROM',
    'Envelope mail address is invalid.  $envelopeFrom',
  );
  var counter = 0;
  for (var a in (message.envelopeTos ?? <String>[])) {
    counter++;
    validate(
      (a.isNotEmpty),
      'ENV_TO_EMPTY',
      'Envelope to address (pos: $counter) is null or empty',
    );
    validate(
      _validAddress(_toAddress(a), message.validator, isEnvelope: true),
      'ENV_TO',
      'Envelope to address is invalid.  $a',
    );
  }

  validate(
    _validAddress(from, message.validator),
    'FROM_ADDRESS',
    'The from address is invalid.  (${message.from})',
  );
  // An empty explicit recipient list uses the header recipients as its envelope.
  final recipientsAreEnvelope = message.envelopeTos?.isNotEmpty != true;
  counter = 0;
  for (var aIn in message.recipients) {
    counter++;
    final a = _toAddress(aIn);

    validate(
      a != null && (a.mailAddress).isNotEmpty,
      'TO_ADDRESS_EMPTY',
      'A recipient address is null or empty.  (pos: $counter).',
    );
    if (a != null) {
      validate(
        _validAddress(a, message.validator, isEnvelope: recipientsAreEnvelope),
        'TO_ADDRESS',
        'A recipient address is invalid.  ($a).',
      );
    }
  }
  for (var aIn in message.ccRecipients) {
    final a = _toAddress(aIn);
    validate(
      a != null && _validAddress(a, message.validator, isEnvelope: recipientsAreEnvelope),
      'CC_ADDRESS',
      'A cc address is invalid.  ($a).',
    );
  }
  // bccRecipients are ignored if envelopeTos is set.
  if (recipientsAreEnvelope) {
    for (var aIn in message.bccRecipients) {
      final a = _toAddress(aIn);
      validate(
        a != null && _validAddress(a, message.validator, isEnvelope: true),
        'BCC_ADDRESS',
        'A bcc address is invalid.  ($a).',
      );
    }
  }
  try {
    var irMessage = MimeMessage(message);
    if (irMessage.envelopeTos.isEmpty) {
      res.add(Problem('NO_RECIPIENTS', 'Mail does not have any recipients.'));
    }
  } on InvalidHeaderException catch (e) {
    res.add(Problem('INVALID_HEADER', e.message));
  } catch (e) {
    res.add(Problem('INVALID_MESSAGE', 'Could not build internal representation.'));
  }
  return res;
}
