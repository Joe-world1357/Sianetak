import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/util/file_sniff.dart';
import '../../../firebase/api_client.dart';
import '../domain/media_models.dart';

enum MediaPurpose { requestPhoto, technicianDocument }

/// Private files, kept in the app's own storage and readable only by permitted accounts.
abstract class MediaRepository {
  Future<UploadedMedia> upload(MediaPurpose purpose, PickedImage file);
  Future<void> remove(String id);
  Future<Uint8List> fetch(String id);
}

class FirebaseMediaRepository implements MediaRepository {
  FirebaseMediaRepository(this._api, this._storage, this._db, this._uid);

  final ApiClient _api;
  final FirebaseStorage _storage;
  final FirebaseFirestore _db;
  final String? Function() _uid;
  final Map<String, Uint8List> _cache = {};

  static final _random = Random.secure();
  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

  /// Uploads straight to Cloud Storage (owner-only path), then asks the server to verify the
  /// real bytes. Only after that is the file usable.
  @override
  Future<UploadedMedia> upload(MediaPurpose purpose, PickedImage file) async {
    final uid =
        _uid() ??
        (throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401));
    final type = sniffContentType(file.bytes);
    if (type == null) {
      throw const ApiException(code: 'UNSUPPORTED_FILE_TYPE', statusCode: 415);
    }
    final id = List.generate(
      24,
      (_) => _alphabet[_random.nextInt(_alphabet.length)],
    ).join();
    try {
      await _storage
          .ref('media/$uid/$id')
          .putData(file.bytes, SettableMetadata(contentType: type));
    } on FirebaseException catch (e) {
      throw _storageError(e);
    }
    return UploadedMedia.fromJson(
      await _api.map('registerMedia', {
        'id': id,
        'purpose': purpose == MediaPurpose.requestPhoto
            ? 'request_photo'
            : 'technician_document',
      }),
    );
  }

  @override
  Future<void> remove(String id) => _api.call('removeMedia', {'id': id});

  @override
  Future<Uint8List> fetch(String id) async {
    final cached = _cache[id];
    if (cached != null) return cached;
    try {
      final meta = await _db.doc('media/$id').get();
      final owner = meta.data()?['ownerId'] as String?;
      if (owner == null) {
        throw const ApiException(code: 'MEDIA_NOT_FOUND', statusCode: 404);
      }
      final bytes = await _storage
          .ref('media/$owner/$id')
          .getData(10 * 1024 * 1024);
      if (bytes == null) {
        throw const ApiException(code: 'MEDIA_NOT_FOUND', statusCode: 404);
      }
      return _cache[id] = bytes;
    } on FirebaseException catch (e) {
      throw _storageError(e);
    }
  }

  ApiException _storageError(FirebaseException e) => switch (e.code) {
    'unauthorized' || 'permission-denied' => const ApiException(
      code: 'MEDIA_NOT_FOUND',
      statusCode: 404,
    ),
    'object-not-found' => const ApiException(
      code: 'MEDIA_NOT_FOUND',
      statusCode: 404,
    ),
    'unavailable' ||
    'retry-limit-exceeded' ||
    'canceled' => const ApiException(code: ApiException.network),
    _ => const ApiException(code: 'INTERNAL', statusCode: 500),
  };
}
