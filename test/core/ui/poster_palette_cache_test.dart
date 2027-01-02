import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/ui/continue_card.dart';

void main() {
  testWidgets('a cover colour survives a restart', (t) async {
    await Hive.openBox(PosterPaletteCache.boxName, bytes: Uint8List(0));
    addTearDown(Hive.close);
    addTearDown(ContinueCard.clearPaletteCache);
    const url = 'https://example.com/cover.png';
    const color = Color(0xff3868bc);

    // Stands in for a colour read earlier, without decoding an image here.
    await Hive.box(PosterPaletteCache.boxName).put(url, color.toARGB32());
    ContinueCard.clearPaletteCache();
    expect(PosterPaletteCache.lookup(url), color);
    expect(await PosterPaletteCache.load(url, null), color);
    expect(PosterPaletteCache.lookup('$url?other'), isNull);
  });
}
