import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/app_controller.dart';
import '../services/llm_service.dart';
import '../services/zip_workspace.dart';

class ZipScreen extends StatefulWidget {
  const ZipScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<ZipScreen> createState() => _ZipScreenState();
}

class _ZipScreenState extends State<ZipScreen> {
  final _editor = TextEditingController();
  final _instruction = TextEditingController();
  ZipWorkspace? _zip;
  String? _open;
  String _status = '';
  bool _busy = false;

  @override
  void dispose() {
    _editor.dispose();
    _instruction.dispose();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      _status = 'Failed: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _pick() => _guard(() async {
        final picked = await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: ['zip'],
            withData: true);
        final bytes = picked?.files.single.bytes;
        if (bytes == null) return;
        _zip = ZipWorkspace.open(bytes);
        _open = null;
        _status = '${_zip!.files.length} files loaded';
      });

  Future<void> _ask() => _guard(() async {
        if (_editor.text.length > 20000) {
          _status = 'This file is too large to send to the agent.';
          return;
        }
        final reply = await LlmService().generate(
          idea: 'Edit the file $_open. Instruction: ${_instruction.text}\n'
              'Return the complete updated file in one code block.\n\n'
              '${_editor.text}',
          settings: widget.controller.settings,
        );
        if (reply.source == 'offline' || reply.code.trim().isEmpty) {
          _status = 'No AI edit was produced.\n${reply.plan}';
          return;
        }
        _editor.text = reply.code;
        _status = 'Review the change, then tap Keep to apply it.';
      });

  Future<void> _export() => _guard(() async {
        final path = await FilePicker.platform.saveFile(
            fileName: 'cortex-edited.zip', bytes: _zip!.save());
        _status = path == null ? 'Save cancelled' : 'ZIP saved';
      });

  @override
  Widget build(BuildContext context) {
    final zip = _zip;
    final open = _open;
    return Scaffold(
      appBar: AppBar(title: Text(open ?? 'ZIP workspace'), actions: [
        IconButton(
            tooltip: 'Upload ZIP',
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.upload_file)),
        if (zip != null)
          IconButton(
              tooltip: 'Save ZIP',
              onPressed: _busy ? null : _export,
              icon: const Icon(Icons.save_alt)),
      ]),
      body: Column(children: [
        if (_busy) const LinearProgressIndicator(),
        if (_status.isNotEmpty)
          Padding(padding: const EdgeInsets.all(8), child: Text(_status)),
        if (zip == null)
          TextButton(
              onPressed: _busy ? null : _pick,
              child: const Text('Choose a ZIP file'))
        else if (open == null)
          Expanded(
            child: ListView(children: [
              for (final name in zip.files.keys)
                ListTile(
                  title: Text(name),
                  onTap: () => setState(() {
                    final text = zip.readText(name);
                    if (text == null) {
                      _status = '$name is not a text file';
                    } else {
                      _editor.text = text;
                      _open = name;
                      _status = '';
                    }
                  }),
                ),
            ]),
          )
        else ...[
          Expanded(
            child: TextField(
                controller: _editor,
                expands: true,
                maxLines: null,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
          TextField(
            controller: _instruction,
            decoration: const InputDecoration(
                hintText: 'Tell the agent what to change'),
          ),
          OverflowBar(children: [
            TextButton(
                onPressed: _busy ? null : _ask,
                child: const Text('Ask agent')),
            TextButton(
                onPressed: () => setState(() => _open = null),
                child: const Text('Discard')),
            TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          zip.writeText(open, _editor.text);
                          _open = null;
                        }),
                child: const Text('Keep')),
          ]),
        ],
      ]),
    );
  }
}
