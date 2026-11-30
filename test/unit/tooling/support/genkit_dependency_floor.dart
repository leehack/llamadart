import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

Version genkitLlamadartFloor(String pubspec) {
  final constraint = _genkitLlamadartConstraint(pubspec);
  if (constraint case VersionRange(
    min: final Version floor,
    includeMin: true,
  )) {
    return floor;
  }
  throw const FormatException(
    'Expected an inclusive lower bound for llamadart',
  );
}

Version genkitLlamadartCeiling(String pubspec) {
  final constraint = _genkitLlamadartConstraint(pubspec);
  if (constraint case VersionRange(
    max: final Version ceiling,
    includeMax: false,
  )) {
    // pub_semver stores `<X` as the pre-release `X-0`; report X.
    return Version(ceiling.major, ceiling.minor, ceiling.patch);
  }
  throw const FormatException(
    'Expected an exclusive upper bound for llamadart',
  );
}

VersionConstraint _genkitLlamadartConstraint(String pubspec) {
  final manifest = loadYaml(pubspec);
  final dependencies = manifest is YamlMap ? manifest['dependencies'] : null;
  final constraintText = dependencies is YamlMap
      ? dependencies['llamadart']
      : null;
  if (constraintText is! String) {
    throw const FormatException('Expected a version constraint for llamadart');
  }

  return VersionConstraint.parse(constraintText);
}
