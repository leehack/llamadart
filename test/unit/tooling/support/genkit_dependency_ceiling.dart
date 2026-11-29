import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

Version genkitLlamadartCeiling(String pubspec) {
  final manifest = loadYaml(pubspec);
  final dependencies = manifest is YamlMap ? manifest['dependencies'] : null;
  final constraintText = dependencies is YamlMap
      ? dependencies['llamadart']
      : null;
  if (constraintText is! String) {
    throw const FormatException('Expected a version constraint for llamadart');
  }

  if (VersionConstraint.parse(constraintText) case VersionRange(
    max: final Version ceiling,
    includeMax: false,
  )) {
    return ceiling.preRelease.length == 1 && ceiling.preRelease.single == 0
        ? Version(ceiling.major, ceiling.minor, ceiling.patch)
        : ceiling;
  }
  throw const FormatException(
    'Expected an exclusive upper bound for llamadart',
  );
}
