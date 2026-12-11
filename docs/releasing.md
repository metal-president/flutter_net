# Releasing

Every release of the packages in this repository follows these steps.

1. **Security review ×3.** Three independent reviews of the changes since the
   last release (for example: a full read-through; supply chain, build files
   and published contents; runtime data flow and untrusted input). Look for
   malicious or unexpected code, secrets, and security weaknesses. Fix every
   finding before continuing.
2. **Accuracy review.** Check code, comments and documentation (README,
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
3. **Dependency review.** For every dependency, read the changelog of each
   version between the lower bound and the newest version, and the security
   advisories (the package's GitHub repository and the GitHub Advisory
   Database). If a known bug or vulnerability affects the packages, raise
   the lower bound to the fixed version in this release.
4. **README review.** Read the README of each package as a new user would:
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
5. **Manual checks.** Checks that CI cannot run:
   <!-- repo-specific: manual-checks -->
   - The `net_image` example on the oldest supported iOS simulator and
     Android emulator: scrolling, going back to a page without flicker,
     offline use, and an image that changes on the server.
   - The `net_http` example on iOS and Android shows the native client.
   - The `net_image` example on the web, including an image without CORS.
   - The `net_svg` example on a device and on the web: the SVG, the
     tinted SVG and the `DecorationImage`.
   <!-- /repo-specific -->
6. **Pull request.** Bump the versions (`pubspec.yaml`, and the podspec and
   the `version` of `android/build.gradle.kts` where a package has them) and
   the changelogs, open a PR and wait for all CI jobs to pass, then
   squash-merge.
   <!-- repo-specific: release-pr -->
   When `net_cache` gets a new minor version, raise the `net_cache`
   constraint of `net_image` and `net_svg` in the same PR; when
   `net_image` does, raise the `net_image` constraint of `net_svg`.
   <!-- /repo-specific -->
7. **Publish** from a clean, up-to-date `main`: `dart pub publish --dry-run`
   (0 warnings), then `dart pub publish`.
   <!-- repo-specific: publish-order -->
   Publish `net_cache` first, then `net_http`, then `net_image`, then
   `net_svg`.
   <!-- /repo-specific -->
8. **Tag** each published package: `<package>-vX.Y.Z`.
