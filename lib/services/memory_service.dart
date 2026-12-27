import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Optional bridge to the local minimemory HTTP service (memory_api/server.py).
///
/// Contract: every method is SAFE to call at any time. None of them ever
/// throws - when the memory service is down, slow, or misbehaving, callers
/// get `false` / `null` / an empty result and Cortex continues without
/// memory. This class never blocks the UI thread (all I/O is async) and
/// never retries in a loop (a single attempt with a short timeout).
class MemoryService {
  /// Default endpoint - the Python service runs on the same device in
  /// Termux, so localhost is correct on Android.
  static const String defaultEndpoint = 'http://127.0.0.1:8765';

  final http.Client _client;
  final Duration timeout;
  String endpoint;

  MemoryService({
    this.endpoint = defaultEndpoint,
    http.Client? client,
    this.timeout = const Duration(milliseconds: 1500),
  }) : _client = client ?? http.Client();

  /// Replaces the endpoint (called when the user edits Settings).
  void configure({String? endpoint}) {
    if (endpoint != null && endpoint.trim().isNotEmpty) {
      this.endpoint = endpoint.trim();
    }
  }

  String get _healthUrl {
    final base = endpoint.endsWith('/') ? endpoint.substring(0, endpoint.length - 1) : endpoint;
    return '$base/health';
  }

  Map<String, String> get _postHeaders => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  Uri _postUri(String path) {
    final base = endpoint.endsWith('/') ? endpoint.substring(0, endpoint.length - 1) : endpoint;
    return Uri.parse('$base$path');
  }

  /// Low-level POST that NEVER throws. Returns null on any failure
  /// (offline, timeout, non-200, malformed JSON, wrong payload shape).
  Future<Map<String, dynamic>?> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = await _client
          .post(_postUri(path), headers: _postHeaders, body: jsonEncode(body))
          .timeout(timeout);
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
      return null;
    } catch (_) {
      // Network errors, timeouts, parse errors: memory is optional, so any
      // failure here simply means "no memory context available".
      return null;
    }
  }

  /// Whether the local memory service is reachable and healthy.
  Future<bool> health() async {
    try {
      final response =
          await _client.get(Uri.parse(_healthUrl)).timeout(timeout);
      if (response.statusCode != 200) return false;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return false;
      return decoded['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// True when the service answered and reported content available.
  Future<MemoryHealth> healthDetail() async {
    try {
      final response =
          await _client.get(Uri.parse(_healthUrl)).timeout(timeout);
      if (response.statusCode != 200) return MemoryHealth.unavailable();
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return MemoryHealth.unavailable();
      return MemoryHealth(
        available: decoded['ok'] == true,
        domains: _stringIntMap(decoded['domains']),
      );
    } catch (_) {
      return MemoryHealth.unavailable();
    }
  }

  /// Routes + retrieves evidence for [query]. Returns null (or empty) when
  /// the service is unavailable or has nothing relevant.
  Future<MemoryRecall?> recall(
    String query, {
    int topK = 8,
    int maxDomains = 3,
  }) async {
    final data = await _post('/memory/recall', {
      'query': query,
      'top_k': topK,
      'max_domains': maxDomains,
    });
    if (data == null || data['status'] == 'ERROR') return null;
    return MemoryRecall(
      query: query,
      domains: (data['domains'] as List? ?? [])
          .map((d) => d.toString())
          .toList(growable: false),
      results: (data['results'] as List? ?? [])
          .whereType<Map>()
          .map(MemoryItem.fromJson)
          .toList(growable: false),
    );
  }

  /// Searches a specific domain (or routed domains when [domain] is null).
  Future<List<MemoryItem>> search(
    String query, {
    String? domain,
    int topK = 8,
  }) async {
    final data = await _post('/memory/search', {
      'query': query,
      if (domain != null && domain.isNotEmpty) 'domain': domain,
      'top_k': topK,
    });
    if (data == null || data['status'] == 'ERROR') return const [];
    return (data['results'] as List? ?? [])
        .whereType<Map>()
        .map(MemoryItem.fromJson)
        .toList(growable: false);
  }

  /// Explicit remember / learn pathway. Returns false when the service is
  /// unavailable - the caller surfaces that, but nothing crashes.
  Future<bool> remember(
    String content, {
    String? domain,
    String? memoryType,
    String? source,
    double? confidence,
  }) async {
    if (content.trim().isEmpty) return false;
    final data = await _post('/memory/remember', {
      'content': content,
      if (domain != null && domain.isNotEmpty) 'domain': domain,
      if (memoryType != null && memoryType.isNotEmpty) 'memory_type': memoryType,
      if (source != null && source.isNotEmpty) 'source': source,
      if (confidence != null) 'confidence': confidence,
    });
    return data != null && data['status'] == 'REMEMBERED';
  }

  /// Explicit Q&A remember pathway.
  Future<bool> rememberQna(
    String question,
    String answer, {
    String domain = 'qna',
    String source = 'user',
  }) async {
    if (question.trim().isEmpty || answer.trim().isEmpty) return false;
    final data = await _post('/memory/remember', {
      'question': question,
      'answer': answer,
      'domain': domain,
      'source': source,
    });
    return data != null && data['status'] == 'REMEMBERED';
  }

  /// Returns the framed, compact MEMORY CONTEXT for [query] (already
  /// deduplicated and size-capped by the server), or null when memory is
  /// unavailable/empty. The original user question is NOT part of the
  /// returned context - the caller appends it separately.
  Future<String?> bundle(
    String query, {
    int maxContextChars = 4000,
  }) async {
    final data = await _post('/memory/bundle', {
      'query': query,
      'max_context_chars': maxContextChars,
    });
    if (data == null || data['status'] != 'SUCCESS') return null;
    final context = data['memory_context'];
    if (context is! String || context.trim().isEmpty) return null;
    return context;
  }

  static Map<String, int> _stringIntMap(dynamic value) {
    if (value is! Map) return const {};
    return value.map(
      (k, v) => MapEntry(k.toString(), v is int ? v : 0),
    );
  }
}

/// Result of a detailed health probe.
class MemoryHealth {
  final bool available;
  final Map<String, int> domains;

  const MemoryHealth({required this.available, required this.domains});

  factory MemoryHealth.unavailable() =>
      const MemoryHealth(available: false, domains: {});

  int get totalMemories => domains.values.fold(0, (a, b) => a + b);
}

/// One retrieved memory item with its provenance metadata.
class MemoryItem {
  final String domain;
  final String content;
  final String memoryType;
  final String source;
  final double confidence;
  final double importance;
  final double score;

  const MemoryItem({
    required this.domain,
    required this.content,
    required this.memoryType,
    required this.source,
    required this.confidence,
    required this.importance,
    required this.score,
  });

  factory MemoryItem.fromJson(Map<dynamic, dynamic> json) {
    double asDouble(dynamic v, [double fallback = 0]) =>
        v is num ? v.toDouble() : fallback;
    return MemoryItem(
      domain: json['domain']?.toString() ?? 'memory',
      content: json['content']?.toString() ?? '',
      memoryType: json['memory_type']?.toString() ?? 'semantic',
      source: json['source']?.toString() ?? 'user',
      confidence: asDouble(json['confidence'], 0.5),
      importance: asDouble(json['importance'], 0.5),
      score: asDouble(json['score']),
    );
  }
}

/// Routed recall result: which domains were selected and their evidence.
class MemoryRecall {
  final String query;
  final List<String> domains;
  final List<MemoryItem> results;

  const MemoryRecall({
    required this.query,
    required this.domains,
    required this.results,
  });

  bool get isEmpty => results.isEmpty;
}
