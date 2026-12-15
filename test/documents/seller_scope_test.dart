import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  group('sellerKey', () {
    test('joins the seller and the local id with a slash', () {
      expect(sellerKey('seller-a', '42'), 'seller-a/42');
      expect(sellerKey('', '42'), '/42');
    });

    test('refuses a slash in the seller id', () {
      expect(
        () => sellerKey('a/b', 'c'),
        throwsA(
          isA<AssertionError>().having(
            (error) => error.message,
            'message',
            'sellerKey parts must not contain "/": sellerId=a/b localId=c',
          ),
        ),
      );
    });

    test('refuses a slash in the local id', () {
      expect(
        () => sellerKey('a', 'b/c'),
        throwsA(
          isA<AssertionError>().having(
            (error) => error.message,
            'message',
            'sellerKey parts must not contain "/": sellerId=a localId=b/c',
          ),
        ),
      );
    });

    test('a slash in one part still refuses a clean-looking other part', () {
      // `!seller.contains && !local.contains` throws here; a `||` mutant
      // would pass because the other part is clean.
      expect(() => sellerKey('a/b', 'c'), throwsA(isA<AssertionError>()));
      expect(() => sellerKey('a', 'b/c'), throwsA(isA<AssertionError>()));
    });
  });
}
