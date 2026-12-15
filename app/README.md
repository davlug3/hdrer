# HDRer Flutter migration

Shared Flutter UI and Dart FFI client for the existing HDRer C ABI. This branch is experimental: no replacement of the existing native apps yet.

The first slice includes explicit angle imports, grouped HDR / rotational projects, SDR stacks, project reopening, stage progress, cancellation and confirmed generated-stage resets.

Remaining: Android/iOS native library packaging, calibrated lens profiles, automatic photo grouping, previews/export parity, cleanup, tests and signed device builds. Native project operations run in worker isolates. The cancellation marker belongs to the project and is cleared before/after a stage. The native engine retains ownership of transactional stage publication.

Do not ship until device validation and feature parity. Flutter and package versions are provisional until the SDK resolves the dependencies and the lockfile is committed.
