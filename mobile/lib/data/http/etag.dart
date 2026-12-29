import 'package:dio/dio.dart';

/// A response body together with the opaque `ETag` header it came with.
class WithEtag<T> {
  const WithEtag(this.data, this.etag);
  final T data;
  final String? etag;
}

/// Reads the `ETag` response header, or null when it is absent or empty.
String? readEtag(Response<Object?> response) {
  final raw = response.headers.value('etag')?.trim();
  if (raw == null || raw.isEmpty) return null;
  return raw;
}

/// A PATCH field that can be left alone, cleared with an explicit `null`, or set.
sealed class PatchField<T> {
  const PatchField();
  const factory PatchField.keep() = PatchFieldKeep<T>;
  const factory PatchField.clear() = PatchFieldClear<T>;
  const factory PatchField.set(T value) = PatchFieldSet<T>;
}

final class PatchFieldKeep<T> extends PatchField<T> {
  const PatchFieldKeep();
}

final class PatchFieldClear<T> extends PatchField<T> {
  const PatchFieldClear();
}

final class PatchFieldSet<T> extends PatchField<T> {
  const PatchFieldSet(this.value);
  final T value;
}

/// Writes [field] into [map] under [key]: `keep` omits the key, `clear` writes an explicit
/// `null`, and `set` writes the value, passed through [encode] when given.
void writePatchField<T>(Map<String, Object?> map, String key, PatchField<T> field, [Object? Function(T)? encode]) {
  switch (field) {
    case PatchFieldKeep():
      break;
    case PatchFieldClear():
      map[key] = null;
    case PatchFieldSet(:final value):
      map[key] = encode == null ? value : encode(value);
  }
}
