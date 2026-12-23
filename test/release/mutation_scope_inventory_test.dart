import 'dart:io';

import 'package:test/test.dart';

/// The targets `mutation-scope.xml` actually lists.
///
/// `mutation_test` 1.8.1 mutates exactly these paths, and a `part` file is NOT
/// pulled in by its library entry — so the scope must name every hand-written
/// source it intends to sweep, and it must name no generated part it does not.
///
/// The scope is the hand-written half of `lib/` only. Generated
/// `*.zorphy.dart` parts are emitted by the `zorphy` builder from the same
/// descriptors that emit the documents they describe, so mutating them measures
/// the generator, not this package, and every equivalent mutant in generated
/// boilerplate would cost a hand-written exclusion proof. They are covered
/// instead by the suite that exercises the documents.
Set<String> scopedTargets(String manifestXml) =>
    RegExp(r'<file>([^<]+)</file>')
        .allMatches(manifestXml)
        .map((m) => m.group(1)!.trim())
        .toSet();

/// A generated output: a Zorphy part or a `build_runner` file.
bool isGeneratedPart(String path) =>
    path.endsWith('.zorphy.dart') || path.endsWith('.g.dart');

/// Hand-written lib sources that a sweep would never mutate.
Set<String> missingFromScope({
  required Iterable<String> libFiles,
  required Set<String> scoped,
}) => libFiles.where((path) => !scoped.contains(path)).toSet();

/// Generated parts that leaked back into the mutation scope.
Set<String> partsInScope({required Set<String> scoped}) =>
    scoped.where(isGeneratedPart).toSet();

/// Manifest entries that name nothing on disk.
Set<String> ghostTargets({
  required Set<String> scoped,
  required bool Function(String path) exists,
}) => scoped.where((path) => !exists(path)).toSet();

/// The `<path> <count>` rows of a `mutation-weights.txt` table.
Map<String, int> weightsTable(String text) {
  final rows = <String, int>{};
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final parts = trimmed.split(RegExp(r'\s+'));
    rows[parts.first] = int.parse(parts[1]);
  }
  return rows;
}

/// Each `<exclude><regex>` paired with the proof comment that precedes it.
///
/// An exclude is global to the scope, so a pattern is only honest while it is
/// unique to the file its proof names: two proofs cannot carry the same
/// pattern, and a pattern cannot outlive the file it was written for.
List<(String proof, String pattern)> exclusionProofs(String manifestXml) =>
    RegExp(
      r'<!--(.*?)-->\s*<regex pattern="([^"]+)"',
      dotAll: true,
    ).allMatches(manifestXml).map((m) => (m.group(1)!, m.group(2)!)).toList();

void main() {
  final manifest = File('mutation-scope.xml').readAsStringSync();
  final scoped = scopedTargets(manifest);
  final libFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .map((file) => file.path)
      .where((path) => path.endsWith('.dart'))
      .toSet();

  test('every hand-written lib source is in the mutation scope', () {
    final missing = missingFromScope(
      libFiles: libFiles.where((path) => !isGeneratedPart(path)),
      scoped: scoped,
    );
    expect(
      missing,
      isEmpty,
      reason:
          'a hand-written source with no scope row is never swept: add it to '
          'mutation-scope.xml in the same change that adds it',
    );
  });

  test('no generated part is in the mutation scope', () {
    expect(
      partsInScope(scoped: scoped),
      isEmpty,
      reason:
          'a generated part in scope reports survivors no hand-written test '
          'can kill; a generator defect belongs to zorphy, not to this repo',
    );
  });

  test('every scope entry exists on disk', () {
    expect(
      ghostTargets(scoped: scoped, exists: (path) => File(path).existsSync()),
      isEmpty,
    );
  });

  test('the scope declares exactly one command, and it is the full suite', () {
    final commands = RegExp(r'<command[^>]*>([^<]+)</command>')
        .allMatches(manifest)
        .map((m) => m.group(1)!.trim())
        .toList();
    expect(commands, hasLength(1));
    // The command IS the per-mutant kill signal: narrowing it to one mirror
    // proves less per mutant while looking green, so the full suite is pinned.
    expect(commands.single, 'dart test -j 2 test');
  });

  test('the weights table names exactly the scope, one row per file', () {
    final weights = weightsTable(
      File('mutation-weights.txt').readAsStringSync(),
    );
    expect(weights.keys.toSet(), scoped);
    expect(weights.values.where((mass) => mass < 0), isEmpty);
  });

  group('exclusion proofs', () {
    final proofs = exclusionProofs(manifest);
    final basenames = scoped.map((path) => path.split('/').last).toSet();

    test('every exclusion pattern is unique', () {
      final patterns = proofs.map((proof) => proof.$2).toList();
      expect(
        patterns.toSet(),
        hasLength(patterns.length),
        reason:
            'an exclude is global to the scope: a pattern shared by two proofs '
            'silences a token in files only one of them reasoned about',
      );
    });

    test('every exclusion proof names a scoped file', () {
      for (final (proof, pattern) in proofs) {
        expect(
          basenames.where(proof.contains),
          isNotEmpty,
          reason:
              'the exclusion of `$pattern` must name the file it exempts, so '
              'a stale proof is visible when that file leaves the scope',
        );
      }
    });
  });

  // The `packages/zuraffa_sqlite` member is a separate package with its own
  // suite: the root gate cannot grade its mutants (the root suite never
  // imports it), so it carries its own manifest and its own command. These
  // checks keep that manifest as honest as the root one.
  group('zuraffa_sqlite member', () {
    const memberRoot = 'packages/zuraffa_sqlite';
    const memberCommand = 'dart test -j 2';
    final memberManifest = File('mutation-scope-sqlite.xml').readAsStringSync();
    final memberScoped = scopedTargets(memberManifest);
    final memberLibFiles = Directory('$memberRoot/lib')
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.path)
        .where((path) => path.endsWith('.dart'))
        .toSet();

    test('every hand-written member source is in the member scope', () {
      expect(
        missingFromScope(
          libFiles: memberLibFiles.where((path) => !isGeneratedPart(path)),
          scoped: memberScoped,
        ),
        isEmpty,
        reason:
            'a member source outside mutation-scope-sqlite.xml is never swept: '
            'add it in the same change that adds it',
      );
    });

    test('no generated member part is in the member scope', () {
      expect(partsInScope(scoped: memberScoped), isEmpty);
    });

    test('every member scope entry exists on disk', () {
      expect(
        ghostTargets(
          scoped: memberScoped,
          exists: (path) => File(path).existsSync(),
        ),
        isEmpty,
        reason: 'entries are spelled from the repository root',
      );
    });

    test('the member scope declares one command: the member full suite', () {
      final commands = RegExp(r'<command([^>]*)>([^<]+)</command>')
          .allMatches(memberManifest)
          .map((m) => (attributes: m.group(1)!, body: m.group(2)!.trim()))
          .toList();
      expect(commands, hasLength(1));
      expect(commands.single.body, memberCommand);
      expect(
        commands.single.attributes,
        contains('working-directory="$memberRoot"'),
        reason:
            'the member suite only resolves from the member directory, and it '
            'is the per-mutant kill signal',
      );
    });

    test('the member scope routes the member package', () {
      final routing = RegExp(r'<package\s([^>]*)/>')
          .allMatches(memberManifest)
          .map((m) => m.group(1)!)
          .where((attributes) => attributes.contains('root="$memberRoot"'))
          .toList();
      expect(routing, hasLength(1));
      expect(routing.single, contains('test-command="$memberCommand"'));
    });

    group('exclusion proofs', () {
      final proofs = exclusionProofs(memberManifest);
      final basenames = memberScoped
          .map((path) => path.split('/').last)
          .toSet();

      test('every exclusion pattern is unique', () {
        final patterns = proofs.map((proof) => proof.$2).toList();
        expect(patterns.toSet(), hasLength(patterns.length));
      });

      test('every exclusion proof names a scoped member file', () {
        for (final (proof, pattern) in proofs) {
          expect(
            basenames.where(proof.contains),
            isNotEmpty,
            reason: 'the exclusion of `$pattern` must name its file',
          );
        }
      });

      test('every exclusion pattern matches exactly one member source', () {
        final sources = {
          for (final path in memberScoped) path: File(path).readAsStringSync(),
        };
        for (final (_, pattern) in proofs) {
          final regex = RegExp(pattern);
          final matching = sources.entries
              .where((entry) => regex.hasMatch(entry.value))
              .map((entry) => entry.key)
              .toList();
          expect(
            matching,
            hasLength(1),
            reason:
                'an exclude is global to the member scope: `$pattern` must '
                'match exactly one source, but it matches $matching',
          );
        }
      });
    });
  });
}
