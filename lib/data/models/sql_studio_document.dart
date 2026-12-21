class SqlStudioDocument {
  const SqlStudioDocument({
    required this.id,
    required this.title,
    required this.sqlText,
    required this.cursorOffset,
    required this.scrollOffset,
    required this.createdAt,
    required this.updatedAt,
    this.folderId,
  });

  final int id;
  final String title;
  final String sqlText;
  final int cursorOffset;
  final double scrollOffset;
  final int? folderId;
  final DateTime createdAt;
  final DateTime updatedAt;

  SqlStudioDocument copyWith({
    String? title,
    String? sqlText,
    int? cursorOffset,
    double? scrollOffset,
    int? folderId,
    bool clearFolder = false,
    DateTime? updatedAt,
  }) {
    return SqlStudioDocument(
      id: id,
      title: title ?? this.title,
      sqlText: sqlText ?? this.sqlText,
      cursorOffset: cursorOffset ?? this.cursorOffset,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      folderId: clearFolder ? null : folderId ?? this.folderId,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
