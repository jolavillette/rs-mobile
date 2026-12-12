import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

// A collection link (retroshare://collection?name=&size=&radix=&files=, as
// the desktop writes them) names a set of files, with their folders. The
// core reads it (rsFiles/parseFilesLink) and downloads every file into the
// download folder of Preferences > Files (rsFiles/requestFiles).

void _say(String message) => unawaited(Fluttertoast.showToast(msg: message));

/// A 64-bit number of the JSON API: {"xint64": n, "xstr64": "n"}, or n.
int _u64(Object? value) {
  if (value is int) return value;
  if (value is Map) {
    return int.tryParse('${value['xstr64']}') ??
        (value['xint64'] is int ? value['xint64'] as int : 0);
  }
  return int.tryParse('$value') ?? 0;
}

/// Shows the files [url] names, then downloads them all if the user says so.
Future<void> openCollectionLink(
  BuildContext context,
  AuthToken token,
  String url,
  String name,
) async {
  Map<dynamic, dynamic> tree;
  try {
    final answer = await rsApiCall(
      '/rsFiles/parseFilesLink',
      authToken: token,
      params: {'link': url},
    );
    final error = answer['retval'];
    if (error is Map && (error['errorNumber'] ?? 0) != 0) {
      final why = '${error['errorMessage'] ?? ''}'.trim();
      _say('This collection link is damaged${why.isEmpty ? '' : ': $why'}.');
      return;
    }
    tree = answer['collection'] as Map;
  } catch (e) {
    _say('Cannot read this collection: $e');
    return;
  }
  final files = (tree['mFiles'] as List? ?? const [])
      .whereType<Map<dynamic, dynamic>>()
      .map((f) => (name: '${f['name'] ?? ''}', size: _u64(f['size'])))
      .toList();
  if (files.isEmpty) {
    _say('This collection has no file.');
    return;
  }
  var total = _u64(tree['mTotalSize']);
  if (total == 0) total = files.fold(0, (sum, f) => sum + f.size);
  if (!context.mounted) return;

  final download = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(name.isEmpty ? 'Collection' : name),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${files.length} file${files.length == 1 ? '' : 's'}, '
              '${gxsSize(total)}. They go to the download folder of '
              'Preferences > Files.',
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: files.length,
                itemBuilder: (_, i) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(
                    files[i].name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(gxsSize(files[i].size)),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Download all'),
        ),
      ],
    ),
  );
  if (download != true) return;
  try {
    final answer = await rsApiCall(
      '/rsFiles/requestFiles',
      authToken: token,
      params: {'collection': tree},
    );
    final error = answer['retval'];
    if (error is Map && (error['errorNumber'] ?? 0) != 0) {
      final why = '${error['errorMessage'] ?? ''}'.trim();
      _say('The download did not start${why.isEmpty ? '' : ': $why'}.');
      return;
    }
    _say('Downloading ${files.length} file${files.length == 1 ? '' : 's'}.');
  } catch (e) {
    _say('The download did not start: $e');
  }
}
