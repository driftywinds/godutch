import 'package:uuid/uuid.dart';

/// The id a create request is sent with. Cloud answers a repeated id with
/// what the first one made, so trying again after an answer got lost can't
/// make a second one -- as long as the retry carries the same id. The same
/// [payload] keeps it; a changed one is a new request.
class RequestId {
  String? _payload;
  String _id = '';

  String forPayload(String payload) {
    if (payload != _payload) {
      _payload = payload;
      _id = const Uuid().v4();
    }
    return _id;
  }

  /// It went through: the same again is meant as another one.
  void done() => _payload = null;
}
