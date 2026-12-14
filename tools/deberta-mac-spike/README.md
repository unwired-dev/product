# DeBERTa Core ML export (spike #831)

The spike converted the four candidates that [#829](https://github.com/unwired-dev/product/issues/829)
froze in `../system-category-benchmark/custom/bundle-v1.json` to Core ML and ran
them in the [concluded categorization spike](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/categorization-spike.md).
Findings and measurements are in [REPORT.md](REPORT.md) and
[MOBILE.md](MOBILE.md); `results/` keeps their raw evidence.

The export tool, its tests, the shape probes, the unattended run scripts and the
summarizer were removed in [#2516](https://github.com/unwired-dev/product/issues/2516).
The [last complete spike](https://github.com/unwired-dev/product/tree/005ce243025d04fa69ddf86969be89327555e1a2/tools/deberta-mac-spike)
includes the export and device instructions. The raw matrices, lifecycle records,
conversion measurements and shape probe stay with the reports because the
original device timings and failures cannot be recreated exactly.

## Reproduce the tables

Run this in Bash or zsh from the repository root with Python 3.12. The archived
summarizer checks the recorded actions and prints both tables without a model
or device.

```bash
(
  set -eo pipefail
  revision=005ce243025d04fa69ddf86969be89327555e1a2
  spike=tools/deberta-mac-spike
  for matrix in host-matrix-2026-10-15.jsonl iphone-matrix-2026-10-26.jsonl; do
    git show "$revision:$spike/summarize.py" | python3 - --check-matrix "$spike/results/$matrix"
  done
  git show "$revision:$spike/summarize.py" | python3 - --check-states "$spike/results/iphone-states-2026-10-26.jsonl"
)
```

## Conversion

Core ML Tools 9.0 converts a traced PyTorch 2.7.0 graph to an FP16 ML Program for
macOS 15 or later, with fixed `[1, max_length]` inputs. INT8 applies per-channel
symmetric linear weight quantization to every large weight, the word embeddings
included; activations stay FP16. The conversion needs three patches to the Hugging
Face DeBERTa v2 model, applied only inside the export tool:

- **Scripted helpers.** Six `@torch.jit.script` functions keep shape-dependent
  control flow that Core ML cannot type (`rel_pos_ids` branch types differ); the
  export traces their Python bodies instead.
- **Attention scale.** The tracer keeps `sqrt(head size)` as an int32, which MIL's
  `sqrt` rejects; a converter override casts it to fp32.
- **Mask fill.** The attention mask fills with fp32's minimum, which becomes `-inf`
  in FP16; fully masked padding rows then turn NaN on the CPU and spread through
  later layers. The export fills with `-1e4`, which leaves every unmasked score
  unchanged.

The original experiments with enumerated or flexible sequence lengths reported
Core ML prediction crashes (SIGSEGV) on macOS 27.0.1. A shape probe reused the FP16
converter and predicted at half and full token budgets on CPU_ONLY. The retained
[enumerated XSmall run](results/shape-deberta-xsmall-body256-enumerated.json)
converted and predicted at 128 tokens, then failed at 256 tokens with Core ML error
`-5`, exit 1 and no signal in 44.7 seconds. The flexible path was not rerun, and the
original SIGSEGV observation has no retained crash log.

NumPy 2.4 and later break Core ML Tools 9.0 (`only 0-dimensional arrays can be
converted`); the export pinned NumPy below 2.4. PyTorch 2.7.1 and later are untested
by Core ML Tools 9.0. Neither dependency-upgrade path has a retained reproduction.
