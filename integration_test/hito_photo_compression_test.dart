import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/lab/offline.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = LabOfflineHttpOverrides();
  testWidgets(
    'native HD JPEG compression preserves orientation and reduces bytes',
    (tester) async {
      final root = await getTemporaryDirectory();
      final results = Directory('${root.path}/photo-compression-evidence');
      await results.create(recursive: true);
      for (final portrait in [false, true]) {
        final width = portrait ? 3000 : 4000;
        final height = portrait ? 4000 : 3000;
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawColor(const ui.Color(0xff76b8e8), ui.BlendMode.src);
        final sample = await rootBundle.load('assets/bus.jpg');
        final codec = await ui.instantiateImageCodec(
          sample.buffer.asUint8List(),
        );
        final frame = await codec.getNextFrame();
        canvas.drawImageRect(
          frame.image,
          ui.Rect.fromLTWH(
            0,
            0,
            frame.image.width.toDouble(),
            frame.image.height.toDouble(),
          ),
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          ui.Paint(),
        );
        final random = Random(42);
        for (var i = 0; i < 50000; i++) {
          canvas.drawCircle(
            ui.Offset(
              random.nextDouble() * width,
              random.nextDouble() * height,
            ),
            1 + random.nextDouble() * 4,
            ui.Paint()
              ..color = ui.Color.fromARGB(
                120,
                random.nextInt(256),
                random.nextInt(256),
                random.nextInt(256),
              ),
          );
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(width, height);
        final png = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
        frame.image.dispose();
        codec.dispose();
        final file = XFile.fromData(png, name: 'synthetic.png');
        final old = await LabMedia.compressForUpload(file);
        final compact = await LabMedia.compressHitoForUpload(file);
        expect(compact.take(2), [255, 216]);
        final decoded = await ui.instantiateImageCodec(compact);
        final output = (await decoded.getNextFrame()).image;
        expect(output.width / output.height, closeTo(width / height, 0.01));
        expect(min(output.width, output.height), greaterThanOrEqualTo(1280));
        expect(compact.length, lessThan(old.length));
        final name = portrait ? 'portrait' : 'landscape';
        await File('${results.path}/$name-before.jpg').writeAsBytes(old);
        await File('${results.path}/$name-after.jpg').writeAsBytes(compact);
        print(
          'COMPRESSION $name: old=${old.length} new=${compact.length} dimensions=${output.width}x${output.height} reduction=${(100 * (1 - compact.length / old.length)).toStringAsFixed(1)}%',
        );
        output.dispose();
        decoded.dispose();
      }
    },
  );
}
