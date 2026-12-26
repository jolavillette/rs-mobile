import 'package:flutter_test/flutter_test.dart';
import 'package:retroshare/common/post_text.dart';

void main() {
  test('plain text keeps its lines', () {
    expect(postTextToHtml('Updated\n\n[ ] #1\r\n[ ] #2'),
        'Updated<br/><br/>[ ] #1<br/>[ ] #2',);
  });

  test('a comparison sign is not a tag', () {
    expect(postTextToHtml('a < b\nb > c'), 'a < b<br/>b > c');
  });

  test('HTML is unchanged', () {
    for (final html in [
      '<p>one</p>\n<p>two</p>',
      'one<br/>\ntwo',
      'see <a href="https://example.org">this</a>\nhere',
    ]) {
      expect(postTextToHtml(html), html);
    }
  });
}
