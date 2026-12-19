import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/download_folder.dart';
import 'package:retroshare/common/finished_download.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// Preferences > Files: where finished downloads go (the app's own storage,
/// which nothing else sees, or the phone's Download/<app name> folder, seen
/// by the Files app), and the files downloaded, to open, share or delete.
class FilesSettingsScreen extends StatefulWidget {
  const FilesSettingsScreen({super.key});

  @override
  State<FilesSettingsScreen> createState() => _FilesSettingsScreenState();
}

class _FilesSettingsScreenState extends State<FilesSettingsScreen> {
  DownloadFolders? _folders;
  final Map<String, List<DownloadedEntry>> _entries = {};
  bool _loading = true;

  /// What runs now (changing the folder, moving, deleting), else null.
  String? _busy;

  AuthToken? get _token =>
      Provider.of<AccountCredentials>(context, listen: false).authtoken;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final folders = await readDownloadFolders(_token);
    final entries = <String, List<DownloadedEntry>>{};
    for (final folder in folders?.all ?? const <String>[]) {
      entries[folder] = await downloadedEntries(folder);
    }
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _entries
        ..clear()
        ..addAll(entries);
      _loading = false;
    });
  }

  static String _size(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return unit == 0 ? '$bytes B' : '${value.toStringAsFixed(2)} ${units[unit]}';
  }

  static String _date(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  static int _total(List<DownloadedEntry> entries) =>
      entries.fold(0, (sum, entry) => sum + entry.size);

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _confirm(String title, String text, String action) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return answer == true;
  }

  Future<void> _run(String what, Future<void> Function() work) async {
    setState(() => _busy = what);
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = null);
      await _load();
    }
  }

  /// The next downloads go to [target]; the files of the current folder may
  /// follow.
  Future<void> _choose(String target) async {
    final folders = _folders;
    final token = _token;
    if (folders == null || token == null) return;
    if (sameFolder(target, folders.current)) return;
    final old = _entries[folders.current] ?? const <DownloadedEntry>[];
    var move = false;
    if (old.isNotEmpty) {
      final answer = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Move the downloaded files?'),
          content: Text(
            '${old.length} ${old.length == 1 ? 'file' : 'files'} '
            '(${_size(_total(old))}) in ${folders.label(folders.current)}. '
            'Move them to ${folders.label(target)}, or leave them where '
            'they are (they stay listed here)?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Leave them'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Move'),
            ),
          ],
        ),
      );
      if (answer == null) return;
      move = answer;
    }
    await _run('Changing the folder...', () async {
      final ok = await setDownloadFolder(token, target);
      if (!ok) {
        _say('The core refused ${folders.label(target)}');
        return;
      }
      if (!move) {
        _say('New downloads go to ${folders.label(target)}');
        return;
      }
      if (mounted) setState(() => _busy = 'Moving ${old.length} files...');
      final moved = await moveEntries(old, target);
      await downloadsChanged(token);
      _say('New downloads go to ${folders.label(target)}; '
          '$moved of ${old.length} moved');
    });
  }

  Future<void> _delete(List<DownloadedEntry> entries, String where) async {
    final token = _token;
    if (token == null || entries.isEmpty) return;
    final text = entries.length == 1
        ? '${entries.first.name} (${_size(entries.first.size)})'
        : '${entries.length} files (${_size(_total(entries))}) in $where';
    if (!await _confirm(
      entries.length == 1 ? 'Delete this file?' : 'Delete every file?',
      '$text. It cannot be undone.',
      'Delete',
    )) {
      return;
    }
    await _run('Deleting...', () async {
      var deleted = 0;
      for (final entry in entries) {
        try {
          await entry.entity.delete(recursive: true);
          deleted++;
        } catch (error) {
          debugPrint('Delete ${entry.entity.path}: $error');
        }
      }
      await downloadsChanged(token);
      _say(
        deleted == entries.length
            ? 'Deleted'
            : 'Deleted $deleted of ${entries.length}',
      );
    });
  }

  Future<void> _open(DownloadedEntry entry) async {
    final result = await OpenFilex.open(entry.entity.path);
    if (result.type != ResultType.done) {
      _say('Could not open it: ${result.message}');
    }
  }

  Widget _folderChoice(ThemeData theme, DownloadFolders folders) {
    final phone = folders.phone;
    final current = folders.inPhoneFolder ? phone! : folders.app;
    final enabled = _busy == null;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ListTile(
            title: Text(
              'Download folder',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              'Where finished downloads go. A download in progress stays '
              'in the app until it is complete.',
            ),
          ),
          RadioGroup<String>(
            groupValue: current,
            onChanged: (value) {
              if (enabled && value != null) _choose(value);
            },
            child: Column(
              children: [
                RadioListTile<String>(
                  value: folders.app,
                  enabled: enabled,
                  title: const Text('In the app'),
                  subtitle: const Text(
                    'Only this app sees them; they go with the app when it '
                    'is removed. Clean them up below.',
                  ),
                ),
                if (phone != null)
                  RadioListTile<String>(
                    value: phone,
                    enabled: enabled,
                    title: Text(folders.label(phone)),
                    subtitle: const Text(
                      "Also in the phone's Files app, to open, share, move "
                      'or delete them there; they stay if the app is '
                      'removed.',
                    ),
                  )
                else
                  const ListTile(
                    enabled: false,
                    title: Text("The phone's Download folder"),
                    subtitle: Text('Needs Android 11 or later'),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SelectableText(
              folders.current,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  Widget _folderFiles(DownloadFolders folders, String folder) {
    final entries = _entries[folder] ?? const <DownloadedEntry>[];
    final isCurrent = sameFolder(folder, folders.current);
    final where = folders.label(folder);
    return Card(
      child: Column(
        children: [
          ListTile(
            title: Text(
              isCurrent ? '$where (current)' : where,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              entries.isEmpty
                  ? 'No downloaded file'
                  : '${entries.length} '
                      '${entries.length == 1 ? 'file' : 'files'} · '
                      '${_size(_total(entries))}',
            ),
            trailing: entries.isEmpty
                ? null
                : TextButton(
                    onPressed:
                        _busy == null ? () => _delete(entries, where) : null,
                    child: const Text('Delete all'),
                  ),
          ),
          for (final entry in entries)
            ListTile(
              dense: true,
              leading: Icon(
                entry.isFolder
                    ? Icons.folder_outlined
                    : Icons.insert_drive_file_outlined,
              ),
              title: Text(entry.name),
              subtitle: Text(
                '${_size(entry.size)} · ${_date(entry.modified)}',
              ),
              onTap: entry.isFolder ? null : () => _open(entry),
              onLongPress: entry.isFolder
                  ? null
                  : () => shareDownloadedFile(entry.entity.path),
              trailing: IconButton(
                tooltip: 'Delete',
                icon: const Icon(Icons.delete_outline),
                onPressed: _busy == null ? () => _delete([entry], where) : null,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final folders = _folders;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Files'),
        bottom: _busy == null
            ? null
            : const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : folders == null
              ? const Center(child: Text('The core did not answer.'))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    // Down to above the system navigation bar.
                    padding: EdgeInsets.fromLTRB(
                      16,
                      16,
                      16,
                      16 + MediaQuery.viewPaddingOf(context).bottom,
                    ),
                    children: [
                      if (_busy != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(_busy!),
                        ),
                      _folderChoice(theme, folders),
                      const SizedBox(height: 10),
                      for (final folder in folders.all)
                        if (sameFolder(folder, folders.current) ||
                            (_entries[folder]?.isNotEmpty ?? false)) ...[
                          _folderFiles(folders, folder),
                          const SizedBox(height: 10),
                        ],
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          'A tap opens a file, a long press shares it '
                          '(to save it elsewhere).',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }
}
