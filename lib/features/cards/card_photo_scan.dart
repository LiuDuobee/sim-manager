import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

import '../../services/card_photo_parser.dart';

/// On-device OCR (ML Kit's bundled Latin + Chinese models) exists on
/// Android / iOS only. The photo never leaves the device.
bool get cardPhotoOcrSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Picks a photo (camera or gallery) and returns its OCR text; null when
/// the user cancels. Throws on permission / recognizer failures. Tests
/// replace it.
typedef CardPhotoReader = Future<String?> Function(ImageSource source);

CardPhotoReader cardPhotoReader = _mlKitRead;

Future<String?> _mlKitRead(ImageSource source) async {
  final shot = await ImagePicker()
      .pickImage(source: source, maxWidth: 2400, imageQuality: 90);
  if (shot == null) return null;
  final input = InputImage.fromFilePath(shot.path);
  final buffer = StringBuffer();
  for (final script in const [
    TextRecognitionScript.latin,
    TextRecognitionScript.chinese,
  ]) {
    final recognizer = TextRecognizer(script: script);
    try {
      buffer.writeln((await recognizer.processImage(input)).text);
    } finally {
      await recognizer.close();
    }
  }
  return buffer.toString();
}

/// 「拍包装/卡托识别」: asks camera vs. gallery, runs local OCR and returns
/// what it found for the form to fill (the user still has to save). Every
/// failure ends in a snackbar and null, leaving manual input.
Future<CardPhotoResult?> recognizeCardPhoto(BuildContext context,
    {bool? supported}) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));
  if (!(supported ?? cardPhotoOcrSupported)) {
    say('当前平台不支持本地识别，请手动填写');
    return null;
  }
  final source = await showModalBottomSheet<ImageSource>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
            key: const Key('photo-camera'),
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('拍照'),
            onTap: () => Navigator.pop(context, ImageSource.camera)),
        ListTile(
            key: const Key('photo-gallery'),
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('从相册选择'),
            onTap: () => Navigator.pop(context, ImageSource.gallery)),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Text('仅在本机识别，照片不上传、不联网', style: TextStyle(fontSize: 12)),
        ),
      ]),
    ),
  );
  if (source == null) return null;
  final String? text;
  try {
    text = await cardPhotoReader(source);
  } catch (e) {
    say('识别失败（可能未授予相机/相册权限），请手动填写');
    return null;
  }
  if (text == null) return null;
  final result = parseCardPhotoText(text);
  if (result.isEmpty) {
    say('没有识别到号码、ICCID 或运营商，请手动填写');
    return null;
  }
  return result;
}
