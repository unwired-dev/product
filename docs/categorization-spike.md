# DeBERTa categorization spike on Mac, iPhone and iPad

[#831](https://github.com/unwired-dev/product/issues/831) and
[#830](https://github.com/unwired-dev/product/issues/830) asked whether the frozen
DeBERTa candidates from [#829](https://github.com/unwired-dev/product/issues/829)
ran practically inside the AppKit React Native host and the Expo client on iPhone
and iPad. This was an isolated research
spike for [#827](https://github.com/unwired-dev/product/issues/827). It changed no
Category assignment, classified no mailbox and had no server fallback. Delivery
stays in [#649](https://github.com/unwired-dev/product/issues/649) and
[#650](https://github.com/unwired-dev/product/issues/650). The findings, with the
measurements and a feasibility recommendation, are in the Mac
[spike report](../tools/deberta-mac-spike/REPORT.md) and the iPhone and iPad
[mobile report](../tools/deberta-mac-spike/MOBILE.md).

## Concluded

The spike answered its question: #831 is complete, and #827 and #830 are closed as
not planned. [#2516](https://github.com/unwired-dev/product/issues/2516) removed its
code: the page and its routing on Mac, iPhone and iPad, the `categorization-spike`
Mock Mail Session and its session in mail-core, the Swift Core ML runner, the mobile
config plugin, the Mac model export tooling and the bundle checks that existed only
for it. No build contains any of them. A checkout that built the spike earlier keeps
its generated iOS project and build outputs: regenerate the iOS project with
`native:generate --clean`, rebuild it with `pnpm ios --no-build-cache`, and delete
`artifacts/macos-inbox/DerivedData` once.

The reports above and the [research note](research/deberta-v3-email-classification.md)
remain the record. The code's last revision is
`005ce243025d04fa69ddf86969be89327555e1a2`, where this page also describes how the
builds were made and verified. On-device categorization
([#649](https://github.com/unwired-dev/product/issues/649)) can restore the Core ML
runner from there.
