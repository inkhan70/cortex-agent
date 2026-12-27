import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Calls the profile routes of the on-device memory service only.
class ProfileApi {
  ProfileApi(this.endpoint);
  final String endpoint;

  Future<Map<String, dynamic>?> call(String path,
      [Map<String, dynamic>? body]) async {
    try {
      final uri = Uri.parse('${endpoint.replaceAll(RegExp(r'/+$'), '')}$path');
      if (uri.host != '127.0.0.1' && uri.host != 'localhost') return null;
      final request = body == null
          ? http.get(uri)
          : http.post(uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(body));
      final response = await request.timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      return jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.endpoint});
  final String endpoint;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final _api = ProfileApi(widget.endpoint);
  Map<String, dynamic>? _data;
  String _status = 'Loading…';

  @override
  void initState() {
    super.initState();
    _run('/profile');
  }

  Future<void> _run(String path, [Map<String, dynamic>? body]) async {
    final data = await _api.call(path, body);
    if (!mounted) return;
    setState(() {
      if (data != null) _data = data;
      _status = data != null
          ? ''
          : 'The request failed. Check that the memory service is running.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('Profile and privacy')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (_status.isNotEmpty) Text(_status),
        TextButton(
            onPressed: () => _run('/profile'), child: const Text('Refresh')),
        if (data != null) ...[
          SelectableText('Profile ID: ${data['id']}\nSystem: ${data['os']}'),
          SwitchListTile(
            title: const Text('Learn from my activity'),
            subtitle: const Text(
                'Counts known language and framework names, and online or offline use, to show your frequent topics. Prompts are not saved. Turning this off deletes the counts.'),
            value: data['tracking'] == true,
            onChanged: (on) => _run('/profile/tracking', {'enabled': on}),
          ),
          for (final row in data['activity'] as List)
            ListTile(
              title: Text('${row['topic']}'),
              subtitle: Text('${row['kind']}'),
              trailing: Text('${row['count']}'),
            ),
          TextButton(
              onPressed: () => _run('/profile/clear', {}),
              child: const Text('Clear learning history')),
          TextButton(
              onPressed: () => Clipboard.setData(
                  ClipboardData(text: jsonEncode(data))),
              child: const Text('Copy profile export')),
          TextButton(
              onPressed: () => _run('/profile/delete', {}),
              child: const Text('Delete profile and start fresh')),
        ],
      ]),
    );
  }
}
