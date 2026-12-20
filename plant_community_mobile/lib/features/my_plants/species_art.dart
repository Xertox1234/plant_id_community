/// Bundled drawings of common houseplants, shown where a plant has no
/// photo of its own. They are drawings on purpose: a photograph there reads
/// as that plant's own picture.
///
/// A genus appears in [_byGenus] only when its houseplant species look
/// alike; a genus whose species differ (Ficus, Dracaena) is listed species
/// by species in [_bySpecies]. A wrong picture is worse than none, so
/// anything else gets no art.
library;

const _dir = 'assets/images/species';

const _byGenus = <String, String>{
  'zamioculcas': 'zamioculcas',
  'chlorophytum': 'chlorophytum',
  'aloe': 'aloe',
  'epipremnum': 'epipremnum',
  'sansevieria': 'sansevieria',
  'spathiphyllum': 'spathiphyllum',
  'calathea': 'calathea',
  'goeppertia': 'calathea',
  'phalaenopsis': 'phalaenopsis',
  'strelitzia': 'strelitzia',
  'nephrolepis': 'nephrolepis',
  'schlumbergera': 'schlumbergera',
};

const _bySpecies = <String, String>{
  'monstera deliciosa': 'monstera_deliciosa',
  'ficus lyrata': 'ficus_lyrata',
  'ficus elastica': 'ficus_elastica',
  'dracaena trifasciata': 'sansevieria',
  'crassula ovata': 'crassula_ovata',
  'pilea peperomioides': 'pilea_peperomioides',
  'philodendron hederaceum': 'philodendron_hederaceum',
};

final _word = RegExp(r'^[a-z]+$');

/// The asset path of the drawing for [scientificName], or null when there
/// is none; [dark] picks the set drawn for a dark screen. Only the Latin name is read, never the name the owner gave:
/// a plant called "Aloe" may be anything.
String? speciesArtAsset(String scientificName, {bool dark = false}) {
  final dir = dark ? '$_dir/dark' : _dir;
  final words = scientificName.trim().toLowerCase().split(RegExp(r'\s+'));
  if (words.isEmpty || !_word.hasMatch(words.first)) return null;
  final genus = words.first;
  if (words.length > 1 && _word.hasMatch(words[1])) {
    final file = _bySpecies['$genus ${words[1]}'];
    if (file != null) return '$dir/$file.jpg';
  }
  final file = _byGenus[genus];
  return file == null ? null : '$dir/$file.jpg';
}
