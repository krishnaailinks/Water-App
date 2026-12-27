/// Underscore-prefixed keys hold bookkeeping such as the label sequence.
/// Check the same normalized key that the form will write to the database.
bool isSpecificationMetadata(String key) => key.trimLeft().startsWith('_');

/// A consistent display order for both product pages, independent of jsonb
/// key ordering. The source map also feeds label printing and stays intact.
List<MapEntry<String, String>> visibleSpecificationRows(
  Map<String, dynamic> specifications,
) =>
    [
      for (final entry in specifications.entries)
        if (!isSpecificationMetadata(entry.key))
          MapEntry(entry.key, '${entry.value}'),
    ]..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
