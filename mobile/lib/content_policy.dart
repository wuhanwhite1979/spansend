/// Open-source Global edition: no built-in keyword censorship.
/// Users control their own contacts and can block/remove peers locally.
abstract final class ContentPolicy {
  static const notice = '';
  static const fileNotice = '';
  static const hidden = '[Hidden]';

  static bool blocked(String raw) => false;

  static void check(String value, {bool file = false}) {}
}
