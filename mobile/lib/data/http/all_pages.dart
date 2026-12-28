/// The largest page the server serves.
const maxPageSize = 100;

/// Every item of a paged list, for pickers and lists that must not stop at the first page.
Future<List<T>> allPages<T>(Future<({List<T> data, int total})> Function(int page, int pageSize) fetch) async {
  final items = <T>[];
  for (var page = 1; ; page++) {
    final next = await fetch(page, maxPageSize);
    items.addAll(next.data);
    if (next.data.isEmpty || items.length >= next.total) return items;
  }
}
