import 'dart:math';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/util/file_sniff.dart';
import '../../../supabase/api_client.dart';
import '../../../supabase/supabase_config.dart';
import '../domain/media_models.dart';

enum MediaPurpose { requestPhoto, technicianDocument }

/// Private files in the Supabase Storage bucket `media` that only the owner, administrators and,
/// for request photos, the people working on the request can read.
abstract class MediaRepository {
  Future<UploadedMedia> upload(MediaPurpose purpose, PickedImage file);
  Future<void> remove(String id);
  Future<Uint8List> fetch(String id);
}

class SupabaseMediaRepository implements MediaRepository {
  SupabaseMediaRepository(this._api, this._client);

  final ApiClient _api;
  final SupabaseClient _client;
  final Map<String, Uint8List> _cache = {};

  static final _random = Random.secure();

  StorageFileApi get _bucket =>
      _client.storage.from(SupabaseConfig.mediaBucket);

  /// A random version-4 UUID (the Storage policy only accepts `<uid>/<uuid>` paths).
  static String _uuid() {
    final b = List<int>.generate(16, (_) => _random.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  /// Uploads straight to Supabase Storage (own folder only; the bucket limits size and type),
  /// then registers the file with the server. Only after that can it be attached.
  @override
  Future<UploadedMedia> upload(MediaPurpose purpose, PickedImage file) async {
    final uid =
        _client.auth.currentUser?.id ??
        (throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401));
    final type = sniffContentType(file.bytes);
    if (type == null) {
      throw const ApiException(code: 'UNSUPPORTED_FILE_TYPE', statusCode: 415);
    }
    final id = _uuid();
    try {
      await _bucket.uploadBinary(
        '$uid/$id',
        file.bytes,
        fileOptions: FileOptions(contentType: type, upsert: false),
      );
    } on StorageException catch (e) {
      throw _storageError(e, uploading: true);
    } catch (e) {
      throw mapSupabaseError(e);
    }
    final json = await _api.map('registerMedia', {
      'id': id,
      'purpose': purpose == MediaPurpose.requestPhoto
          ? 'request_photo'
          : 'technician_document',
    });
    _cache[id] = file.bytes;
    return UploadedMedia.fromJson(json);
  }

  @override
  Future<void> remove(String id) async {
    _cache.remove(id);
    final res = await _api.call('removeMedia', {'id': id});
    final path = res is Map ? res['path'] as String? : null;
    if (path != null) {
      // Best effort: Storage refuses once the file is attached to a request.
      await _bucket.remove([path]).catchError((_) => <FileObject>[]);
    }
  }

  @override
  Future<Uint8List> fetch(String id) async {
    final cached = _cache[id];
    if (cached != null) return cached;
    final info = await _api.map('mediaPath', {'id': id});
    try {
      return _cache[id] = await _bucket.download(info['path'] as String);
    } on StorageException catch (e) {
      throw _storageError(e);
    } catch (e) {
      throw mapSupabaseError(e);
    }
  }

  ApiException _storageError(StorageException e, {bool uploading = false}) {
    final message = e.message.toLowerCase();
    if (e.statusCode == '413' || message.contains('exceeded the maximum')) {
      return const ApiException(code: 'FILE_TOO_LARGE', statusCode: 413);
    }
    if (e.statusCode == '415' || message.contains('mime type')) {
      return const ApiException(code: 'UNSUPPORTED_FILE_TYPE', statusCode: 415);
    }
    if (!uploading && const {'400', '403', '404'}.contains(e.statusCode)) {
      return const ApiException(code: 'MEDIA_NOT_FOUND', statusCode: 404);
    }
    if (e.statusCode == '403') {
      return const ApiException(code: 'FORBIDDEN', statusCode: 403);
    }
    return ApiException(code: 'INTERNAL', statusCode: 500, message: e.message);
  }
}
