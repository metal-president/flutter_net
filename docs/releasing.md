# Releasing

Every release of the packages in this repository follows these steps.

1. **Accuracy review.** Check code, comments and documentation (README,
   CHANGELOG, `docs/`, dartdoc) for mistakes and outdated information,
   verified against the official documentation. If a new version of a
   platform or SDK below has been released since the last release, review
   what changed and update code and docs for it (new or deprecated APIs,
   changed behavior, version requirements).
   <!-- repo-specific: platforms -->
   - The HTTP caching standard (RFC 9111) and the related RFCs listed in
     the `net_cache` README.
   - Flutter's image APIs (`ImageProvider`, `ImageCache`,
     `ImageStreamCompleter`) and the web image behavior.
   - NSURLSession (`cupertino_http`) and Cronet (`cronet_http`): cache
     settings and connectivity behavior.
   <!-- /repo-specific -->
2. **Dependency review.** For every dependency, read the changelog of each
   version between the lower bound and the newest version, and the security
   advisories (the package's GitHub repository and the GitHub Advisory
   Database). If a known bug or vulnerability affects the packages, raise
   the lower bound to the fixed version in this release.
   <!-- repo-specific: dependency-review -->
   The web worker of `net_svg` contains compiled code of the packages in
   `svg_worker_licenses.txt` (next to it) and of the Dart SDK. An app does
   not get a fix in them for the web by updating them: update
   `pubspec.lock` or `.fvmrc`, compile the worker again
   (`dart run tool/build_svg_worker.dart`), and release `net_svg`.
   <!-- /repo-specific -->
3. **README review.** Read the README of each package as a new user would:
   - Is it clear what the package is for, what it can do and when to use it?
   - Can a new user follow the setup (prerequisites, platform settings,
     dependencies, imports) and the first example without missing steps?
   - Is the text easy to read: short sentences, no repeated notes, details
     after the basics?
   - Does each statement about a platform, an SDK or a dependency
     (behavior, limits, required settings) link to its source wherever one
     exists, preferably the official documentation? Do the links still lead
     to the right pages?

   CI compiles the Dart examples of every package README
   (`tool/check_readme_snippets.dart`); this review covers what it cannot.
   <!-- repo-specific: readme-review -->
   <!-- /repo-specific -->
4. **Manual checks.** Checks that CI cannot run:
   <!-- repo-specific: manual-checks -->
   - The `net_image` example on the oldest supported iOS simulator and
     Android emulator: scrolling, going back to a page without flicker,
     offline use, and an image that changes on the server.
   - The `net_http` example on iOS and Android shows the native client.
   - The `net_image` example on the web, including an image without CORS.
   - The `net_svg` example on a device and on the web: the SVG, the
     tinted SVG and the `DecorationImage`. On the web, as release builds
     with JavaScript and with WebAssembly (`flutter build web --base-href
     /app/`, also with `--wasm`), served below `/app/`. `flutter create
     --platforms=web .` in the example makes its web files first; do not
     commit them.
   - Many random SVG files, with a new seed (see "Random SVG files" in
     [development.md](development.md#random-svg-files)).
   <!-- /repo-specific -->
5. **Pull request.** Bump the versions (`pubspec.yaml`, and the podspec and
   the `version` of `android/build.gradle.kts` where a package has them) and
   the changelogs, open a PR and wait for all CI jobs to pass. Fixes go
   into pull requests of their own, before this one.
   <!-- repo-specific: release-pr -->
   When `net_cache` gets a new minor version, raise the `net_cache`
   constraint of `net_image` and `net_svg` in the same PR; when
   `net_image` does, raise the `net_image` constraint of `net_svg`.
   With each new version of `net_svg`, change `worker_version.dart` too, and
   compile the web worker again (`dart run tool/build_svg_worker.dart`).
   <!-- /repo-specific -->
6. **Security review ×3.** On the last commit of the release PR, brought up
   to date with `main`, three independent reviewers, none of whom wrote the
   changes, review the current code of every package to be released, not
   only the changes since the last release:
   - every promise in the Security section of
     [development.md](development.md#security), against the code and the
     tests, and places where protected data is kept that it does not list;
   - untrusted input, entry points that other apps can reach, the supply
     chain, build files and published contents, including malicious or
     unexpected code and secrets;
   - what leaves the package (logs, exceptions, files, backups, requests),
     also when an operation fails, runs at the same time as another or is
     cut off by the end of the app.

   Any open finding stops the release, whatever its severity. Documenting a
   weakness, leaving it for the next version or skipping its test does not
   close it. After any change to the release PR, new reviewers repeat all
   three reviews. When a promise is found broken twice in a row, stop and
   change the design that keeps breaking.

   When they find nothing, set the `security-review` status on that commit
   and squash-merge.
7. **Publish** from a clean, up-to-date `main` whose files are those of the
   reviewed commit (`git diff <reviewed commit> main` shows nothing):
   `dart pub publish --dry-run` (0 warnings), then `dart pub publish`.
   <!-- repo-specific: publish-order -->
   Publish `net_cache` first, then `net_http`, then `net_image`, then
   `net_svg`.
   <!-- /repo-specific -->
8. **Tag** each published package: `<package>-vX.Y.Z`.

## Fixing a vulnerability

A weakness in a published version stays private until its fix is published:
until then, nothing about it goes into a public pull request, commit,
issue, changelog, or name of a branch or test. The private
fork below takes the place of the public pull request of step 5; the other
steps above still apply.

1. Open a draft security advisory with the affected versions, the
   conditions, the impact and a workaround.
2. Prepare the fix and the release (versions, changelogs) in the temporary
   private fork of the advisory.
   [CI does not run there and branch rules are not enforced](https://docs.github.com/en/code-security/tutorials/fix-reported-vulnerabilities/collaborate-in-a-fork),
   so run the checks of [development.md](development.md#checks) and the
   reviews above by hand, and record the results in the advisory.
3. Merge, publish the packages right after, then publish the advisory.
4. Find out which review or test should have caught it, add what was
   missing, and look for the same mistake in the rest of the code.
