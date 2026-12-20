import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/species_art.dart';

void main() {
  const dir = 'assets/images/species';

  test('a genus whose houseplants look alike matches on the genus', () {
    expect(speciesArtAsset('Zamioculcas zamiifolia'), '$dir/zamioculcas.jpg');
    expect(speciesArtAsset('  aloe VERA '), '$dir/aloe.jpg');
    expect(speciesArtAsset('Epipremnum'), '$dir/epipremnum.jpg');
  });

  test('a cultivar or author suffix does not stop the match', () {
    expect(
      speciesArtAsset("Epipremnum aureum 'Marble Queen'"),
      '$dir/epipremnum.jpg',
    );
    expect(
      speciesArtAsset('Monstera deliciosa Liebm.'),
      '$dir/monstera_deliciosa.jpg',
    );
  });

  test('a mixed genus matches only the listed species', () {
    expect(speciesArtAsset('Ficus lyrata'), '$dir/ficus_lyrata.jpg');
    expect(speciesArtAsset('Ficus benjamina'), isNull);
    expect(speciesArtAsset('Ficus'), isNull);
    expect(speciesArtAsset('Monstera adansonii'), isNull);
    expect(speciesArtAsset('Dracaena trifasciata'), '$dir/sansevieria.jpg');
    expect(speciesArtAsset('Dracaena marginata'), isNull);
  });

  test('no Latin name, an unknown genus or junk gets no art', () {
    expect(speciesArtAsset(''), isNull);
    expect(speciesArtAsset('   '), isNull);
    expect(speciesArtAsset('Quercus robur'), isNull);
    expect(speciesArtAsset('× Aloe'), isNull);
    expect(speciesArtAsset('aloe2 vera'), isNull);
  });

  test('every drawing the lookup can return is bundled', () {
    const names = [
      'Zamioculcas',
      'Chlorophytum',
      'Aloe',
      'Epipremnum',
      'Sansevieria',
      'Spathiphyllum',
      'Calathea',
      'Goeppertia',
      'Phalaenopsis',
      'Strelitzia',
      'Nephrolepis',
      'Schlumbergera',
      'Monstera deliciosa',
      'Ficus lyrata',
      'Ficus elastica',
      'Dracaena trifasciata',
      'Crassula ovata',
      'Pilea peperomioides',
      'Philodendron hederaceum',
    ];
    for (final name in names) {
      final path = speciesArtAsset(name);
      expect(path, isNotNull, reason: name);
      expect(File(path!).existsSync(), isTrue, reason: '$name -> $path');
      final night = speciesArtAsset(name, dark: true)!;
      expect(night, contains('/dark/'));
      expect(File(night).existsSync(), isTrue, reason: '$name -> $night');
    }
  });
}
