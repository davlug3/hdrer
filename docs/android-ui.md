# Android UI modernization

Official guidance: https://github.com/android/skills and https://developer.android.com/tools/agents/android-skills. Reviewed edge-to-edge and adaptive SKILL.md. Existing Compose BOM is 2024.12.01; do not introduce newer experimental APIs without dependency verification. This pass uses explicit safe drawing insets, adjustResize, system dark mode/dynamic colors, accessible radio rows, and task-oriented tabs with constrained content width. It does not implement Navigation 3 or adaptive multi-pane navigation; those require a deliberate dependency migration. Android CLI installation is not performed by GitHub connector. On a local Android CLI workstation run `android skills list` and `android skills add --all --project=.` from repository root.

## Verification
- Build APK in Personal mobile builds CI.
- On device: import, analyze, move groups, create, run/rerun, cancel, export and clear generated files.
- Verify keyboard, gesture and three-button navigation, landscape/tablet, dark/light, enlarged fonts and TalkBack.
- Screenshot tests and device verification remain pending.
