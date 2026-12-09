import 'package:dsh_app/ui/apps/paw_native_document.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('host accepts the current 109/15 action contract', () {
    expect(pawMaxWorkbenchActions, greaterThanOrEqualTo(109));
    expect(pawActionCountWithinLimit(84, 13), isTrue);
    expect(pawActionCountWithinLimit(109, 15), isTrue);
    expect(pawActionCountWithinLimit(256, 15), isTrue);
  });

  test('host still rejects an unbounded action contract', () {
    expect(pawActionCountWithinLimit(257, 15), isFalse);
    expect(pawActionCountWithinLimit(109, 257), isFalse);
  });
}
