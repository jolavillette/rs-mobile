final _htmlTag = RegExp(r'</?[a-zA-Z][a-zA-Z0-9]*(\s[^>]*)?/?>');

/// The body of a post, ready to be shown as HTML. The desktop sends a post
/// written without any formatting as plain text: its line breaks, which HTML
/// shows as spaces, become <br/>. A body that has tags is returned unchanged.
String postTextToHtml(String body) {
  if (_htmlTag.hasMatch(body)) return body;
  return body.replaceAll(RegExp(r'\r\n|\r|\n'), '<br/>');
}
