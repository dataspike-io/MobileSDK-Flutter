import 'dart:io';
import 'dart:typed_data';

/// A file of the test set, from the folder or over HTTP.
Future<Uint8List> readTestSetFile(String testSetDir, String path) async {
  if (!testSetDir.startsWith('http')) {
    return File('$testSetDir/$path').readAsBytes();
  }
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse('$testSetDir/$path'));
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('${response.statusCode} for $path');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  } finally {
    client.close();
  }
}
