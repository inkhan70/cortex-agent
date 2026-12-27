import 'package:flutter/foundation.dart';

/// Role of the message sender in the conversation pipeline.
enum MessageRole { user, assistant, system }

/// Represents a single message within the Cortex chat conversation.
@immutable
class ChatMessage {
  final String id;
  final MessageRole role;
  final String content;
  final DateTime timestamp;
  final bool isCode;
  final String? codeLanguage;

  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.timestamp,
    this.isCode = false,
    this.codeLanguage,
  });

  /// Convenience getter to maintain backward compatibility with UI components.
  bool get isUser => role == MessageRole.user;

  /// Convenience getter to maintain field mapping across legacy views.
  String get text => content;

  /// Returns a copy of [ChatMessage] with updated fields.
  ChatMessage copyWith({
    String? id,
    MessageRole? role,
    String? content,
    DateTime? timestamp,
    bool? isCode,
    String? codeLanguage,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      role: role ?? this.role,
      content: content ?? this.content,
      timestamp: timestamp ?? this.timestamp,
      isCode: isCode ?? this.isCode,
      codeLanguage: codeLanguage ?? this.codeLanguage,
    );
  }

  /// Converts message instance to JSON map for local storage.
  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role.name,
        'content': content,
        'timestamp': timestamp.toIso8601String(),
        'isCode': isCode,
        'codeLanguage': codeLanguage,
      };

  /// Constructs [ChatMessage] safely from JSON with defensive fallbacks.
  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawRole = json['role']?.toString().toLowerCase();

    // Check fallback legacy fields ('text' or 'isUser') for backward compatibility
    final rawContent = json['content']?.toString() ?? json['text']?.toString() ?? '';
    final legacyIsUser = json['isUser'] as bool?;

    MessageRole parsedRole;
    if (rawRole != null && rawRole.isNotEmpty) {
      parsedRole = MessageRole.values.firstWhere(
        (r) => r.name.toLowerCase() == rawRole,
        orElse: () => MessageRole.assistant,
      );
    } else if (legacyIsUser != null) {
      parsedRole = legacyIsUser ? MessageRole.user : MessageRole.assistant;
    } else {
      parsedRole = MessageRole.assistant;
    }

    return ChatMessage(
      id: json['id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
      role: parsedRole,
      content: rawContent,
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ?? DateTime.now(),
      isCode: json['isCode'] as bool? ?? false,
      codeLanguage: json['codeLanguage']?.toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessage &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          role == other.role &&
          content == other.content &&
          timestamp == other.timestamp &&
          isCode == other.isCode &&
          codeLanguage == other.codeLanguage;

  @override
  int get hashCode =>
      id.hashCode ^
      role.hashCode ^
      content.hashCode ^
      timestamp.hashCode ^
      isCode.hashCode ^
      codeLanguage.hashCode;

  @override
  String toString() => 'ChatMessage(${role.name}: ${content.length} chars)';
}
