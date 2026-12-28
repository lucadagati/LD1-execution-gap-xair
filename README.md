# XAIR — eXecution-time Action Intent Runtime

Reference implementation, experiment suites, and frozen data for the paper
*Execution-Time Validation of Context-Carrying Action Intents in Industrial
Cyber-Physical Systems* (D'Agati, Tricomi, Mirto, Merlino), preprint arXiv:2610.27971
(doi 10.48550/arXiv.2610.27971).
The release used in the article (v1.8.1) is archived on Zenodo:
[doi 10.5281/zenodo.25726611](https://doi.org/10.5281/zenodo.25726611)
(all versions: [10.5281/zenodo.25725948](https://doi.org/10.5281/zenodo.25725948)).
The archive is the tagged release; later commits on `main` change only this README and the citation metadata.

XAIR validates **AIS action intents** (JSON Schema in `schemas/`) against a
versioned plant-context snapshot at validation time `t_v`. Before the
middleware release at `t_m`, the actuator gateway either rechecks the versions
of the context the intent depends on at `t_g` (optimistic), asks XAIR for an
atomic authorization commit at `t_c` serialized with every context update, or
releases through a command that the controller owning the context executes at
`t_a` only if its own state is unchanged.

Authorization, commit, release, and effect are distinct lifecycle states
(`AUTHORIZED`, `COMMITTED`, `RELEASED`, `EFFECT_CONFIRMED` / `FAILED` /
`UNKNOWN_EFFECT`, or `WITHHELD`): an intent is never reported as executed because
it was authorized or committed. The AIS contract, the lifecycle, the HTTP API, the
trust model, and the limits of enforcement are documented in
[docs/AIS.md](docs/AIS.md).

## Checking the results

**Check the published numbers in about 10 minutes, without root, special hardware or a network.**
Python 3.12 or later is needed. Docker is not, because the tests use the in-memory store.

```bash
./scripts/ensure_venv.sh                    # creates .venv and installs the package with its test dependencies
.venv/bin/python -m pytest -q tests         # unit tests of the runtime
./scripts/regenerate_from_data.sh           # rebuilds every generated table and number of the paper from data/execution-gap/
                                            # and compares them byte by byte with the paper's copies (expected: 0 different)
.venv/bin/python scripts/reproduce.py --list   # paper experiment -> scripts and data files
.venv/bin/python scripts/make_manifest.py --check data   # SHA-256 of every published data file
```

**Where each result of the paper comes from.** The experiment names are those of the paper (E1–E9 and variants).
`python scripts/reproduce.py <name>`, for example `E4-HW`, lists the exact files.

| Paper | Content | Per-trial data (`data/execution-gap/`) | Script that writes the table or figure |
|---|---|---|---|
| Fig. 6 | key results: escape offsets, A–B–A, revocations | `distributed/`, `physical/`, `lan/`, `openplc/`, `hwplc/`, `review/` | `experiments/plot_key_results.py` |
| Table 6 | E4, E4-ABA: effects at the emulated controller, by release path | `distributed/`, `physical/`, `lan/` (`e21_cell_*.csv`) | `experiments/make_paper_tables.py` |
| Table 7 | E4-HW, E4-HW-ABA: hardware (FPGA) controller | `hwplc/` | `experiments/make_rev2_tables.py` |
| Table A.1 | TLA+ model checking (TLC) | `formal/results.csv` (model in `formal/ExecGap.tla`) | `experiments/make_rev2_tables.py` |
| Table A.2 | E4-HW-ABA by scan period and pause–resume gap | `hwplc/aba*/` | `experiments/make_rev2_tables.py` |
| Table A.3 | E1-llm: language-model producers | `e1_llm/` | `experiments/make_rev2_tables.py` |
| Tables S1–S5 | Supplementary Material: campaigns, E3-ABA, E3-deadline, E7, E6 | `distributed/`, `review/`, `embedded*/` | `make_paper_tables.py`, `analyze_review.py` |
| Tables S6–S8 | Supplementary Material: E1 per testbed, E2 by coherence policy and delay, E1-classes | `e1_baselines.csv`, `e9_consistency_sweep.csv`, `e14_variants.csv`, `distributed/`, `physical/`, `lan/` | `make_paper_tables.py` |
| Numbers in the text | macros of `generated/numbers*.tex` | all of the above | the three scripts above, run by `regenerate_from_data.sh` |

Tables 1–5 and 8 of the paper describe the design, the related work and the testbeds and contain no measured data.

Data directories follow the testbeds of the paper: `distributed/` is the containerized testbed (D), `physical/` the
wide-area node (P), `lan/` the LAN node (L), `embedded/` the boards (B), `openplc/` the OpenPLC runtime and `hwplc/` the
FPGA controller; files at the top of `data/execution-gap/` come from the single host (S). File and script names use
artifact identifiers, which differ from the paper's: for example, the paper's E2 is artifact E9
(`e9_consistency_sweep.csv`), its E4 is E21 and its E6 is E20. `experiments.yaml` lists the full mapping.
[`docs/detailed-results/detailed_results.pdf`](docs/detailed-results/detailed_results.pdf) gives the protocol and the
per-condition tables of every experiment, including the model checking, the hardware controller and the language-model
producers (Section 21).

**What needs special equipment.** Re-running a campaign, as opposed to checking its published data, needs the
testbed it was measured on:

| Experiment | Needs |
|---|---|
| E4-HW, E4-HW-ABA | Digilent USB104 A7 (Artix-7) attached to a VisionFive 2 board; bitstream in `hardware/hwplc/` |
| E7 and the board runs of E5 | Raspberry Pi 4 and VisionFive 2 reachable over ssh |
| E1-llm | a local Ollama server with `llama3.1:8b` and `qwen2.5:14b-instruct` (a GPU is advisable) |
| distributed testbed, E9-impair | root (network namespaces, netem) and Docker |
| E4-PLC | an OpenPLC_v3 image (`xair-openplc`) and a host with at least 38 CPUs, or adapted `taskset` ranges |
| networked nodes (LAN, wide area) | a second machine |
| TLA+ model checking | Docker (the script runs TLC in an `eclipse-temurin` container and downloads `tla2tools.jar` v1.8.0, checksum in `formal/tla2tools.sha256`): `formal/run_tlc.sh` |

## Layout

```
xair/            runtime package (core: validation, lifecycle FSM, context store; adapters: FastAPI server)
schemas/         AIS v1 JSON Schema (revision 1.1; see docs/AIS.md)
examples/        example intents
tests/           unit tests (+ opt-in HTTP integration tests)
scripts/         stack start/stop, actuator gateway, ROS witness, campaign and verification scripts
experiments/     one script per suite (run_e*.py), aggregation, figures, EVALUATION.md
experiments.yaml  paper experiment identifiers -> artifact identifiers, scripts and data (scripts/reproduce.py)
simulation/      Gazebo industrial cell (E8) and OPC UA bridge (E15)
docker/          ROS 2 Jazzy/Gazebo image (E8), distributed-testbed compose file, OPA policy, OpenPLC program (E24)
data/execution-gap/   frozen per-trial data behind every number in the paper
docs/detailed-results/ protocols, per-condition tables, and detailed results (PDF + LaTeX source),
                 regenerated from data/execution-gap/ by scripts/build_detailed_results.sh
docs/AIS.md      AIS contract, lifecycle states, HTTP API, trust model, versioning
journal/         manuscript — local only, git-ignored, never published
```

`experiments/results/` is the scratch output of any run (git-ignored);
`scripts/sync_paper_outputs.sh` freezes a complete campaign into `data/execution-gap/`.
The detailed-results document, [`docs/detailed-results/detailed_results.pdf`](docs/detailed-results/detailed_results.pdf),
gives the protocols, per-condition tables, and full results behind the paper's evaluation.

## Quick start

```bash
./scripts/ensure_venv.sh          # .venv (Python >= 3.12, via uv if present) + install -e ".[dev]"
.venv/bin/python -m pytest -q tests
./scripts/start_full_stack.sh     # Redis (docker) + XAIR :8080 + gateway :9092
./scripts/verify_e2e.sh
./scripts/stop_full_stack.sh
```

Ports and endpoints are configurable (`XAIR_PORT`, `ADAPTER_HTTP_PORT`,
`ADAPTER_WS_PORT`, `REDIS_URL`; empty `REDIS_URL` = in-memory store). Example
for a shared host:

```bash
XAIR_PORT=18080 ADAPTER_HTTP_PORT=19092 ADAPTER_WS_PORT=19091 \
REDIS_URL=redis://127.0.0.1:6379/1 ./scripts/run_paper_campaign.sh
```

## Reproducing the paper

The commands use the artifact identifiers of the experiments (E8-Gazebo, E24, ...); `python scripts/reproduce.py --list`
and `experiments.yaml` map them to the experiment names E1–E9 of the paper. The OpenPLC runs use OpenPLC_v3 at the
checkout `b5d4135` (the data record it); `scripts/run_openplc.sh` pins cores 16–37 and needs a host with at least
38 CPUs, or adapted `taskset` ranges.

| Step | Command | Output |
|------|---------|--------|
| Single-host HTTP campaign (E0–E4, E9–E14, ~25 min) | `./scripts/run_paper_campaign.sh` | `experiments/results/` |
| Check the published numbers: summary, generated LaTeX tables and macros, and figures rebuilt from the frozen CSVs (read-only on `data/`). All generated LaTeX files are compared byte by byte with `journal/generated/` or, in the public tree, `docs/detailed-results/generated/`; the figures are written but not compared, since their PDF metadata carry the creation date | `./scripts/regenerate_from_data.sh [OUT_DIR]` | `OUT_DIR` (default: temp dir) |
| Freeze a new single-host campaign (overwrites the files it copies into `data/execution-gap/`, deletes nothing) + summary + figures + generated tables + detailed-results document | `./scripts/sync_paper_outputs.sh` | `data/execution-gap/`, `docs/detailed-results/` |
| E8-Gazebo in container (ROS 2 Jazzy + Gazebo Harmonic) | `./scripts/run_e8_docker.sh 30 <tag>` | `experiments/results/e8_gazebo_campaign<tag>.csv` |
| E8-Gazebo on a native Jazzy host | `./scripts/run_e8_gazebo_full.sh 30 <tag>` | same |
| E6 netem in a network namespace (root) | `sudo ./scripts/run_e6_netns.sh 30 10 500` | `experiments/results/e6_network.csv` |
| E4/E12 on reserved cores + dedicated Redis | `./scripts/run_pinned_perf.sh` | `experiments/results/pinned/` |
| Distributed testbed (Redis, OPA, XAIR, cell controller, gateway, producers in containers; netem delay; root) | `sudo ./scripts/run_distributed.sh 0.5ms 0.1ms` | `experiments/results/distributed/` |
| Physical remote node (gateway + cell controller on another machine) | `PHYS_HOST=user@host ./scripts/run_physical.sh` | `experiments/results/physical/` |
| Physical nodes on one LAN (XAIR + producers on one machine, gateway + controller on another) | `CORE_HOST=.. CORE_IP=.. EDGE_HOST=.. EDGE_IP=.. ./scripts/run_lan.sh` | `experiments/results/lan/` |
| E23 predicate-truth scaling (0–10 000 predicates, document vs hash layout; docker) | `cd experiments && python run_e23_truth_scaling.py` | `experiments/results/scaling/` |
| E24 conditional actuation on OpenPLC v3 (image built from an OpenPLC_v3 checkout as `xair-openplc`) | `./scripts/run_openplc.sh` | `experiments/results/openplc/` |
| E25 on an embedded board (Raspberry Pi 4 / VisionFive 2 over ssh; uv on the board) | `BOARD=rpi4 ./scripts/run_embedded.sh` (`REDIS_BIN=...` where no docker) | `experiments/results/embedded/<board>/` |
| E20 production-log prevalence (offline part only) | `cd experiments && python run_e20_mes.py --offline-only` | `experiments/results/` |
| E20 paired live replay on the distributed testbed (every decision through every gate; ~25 min; root) | `SUITES=e20 OUT_SUB=distributed/e20_paired sudo ./scripts/run_distributed.sh 0.5ms 0.1ms` | `experiments/results/distributed/e20_paired/` |
| All distributed campaigns (5 repetitions + sensitivity; ~4 h) | `sudo ./scripts/run_distributed_campaigns.sh` | `experiments/results/distributed/{,campaigns,sensitivity}` |
| E15 OPC UA (needs `asyncua`) | `.venv/bin/python experiments/run_e15_opcua_hil.py --runs 30` | `experiments/results/e15_opcua_hil.csv` |
| E4-HW / E4-HW-ABA on the FPGA controller (bitstream loaded, board over ssh) | `BOARD_SSH="ssh <board>" CAMPAIGN=1 [ABA_GAP_MS=20] [SCAN_MS=1] ./scripts/run_hwplc.sh` | `experiments/results/hwplc/` |
| E1-llm with local language models (Ollama) | `./scripts/run_e1_llm.sh` | `experiments/results/e1_llm/` |
| TLA+ model checking (Docker) | `formal/run_tlc.sh` | `formal/results.csv` |
| Tables of TLA+, E4-HW and E1-llm | `.venv/bin/python experiments/make_rev2_tables.py --published --out <dir>` | `<dir>` |
| Smoke check (scratch dir) | `./scripts/verify_reproduction.sh` | temp dir |
| Artifact check (frozen dataset complete, tests) | `./scripts/verify_artifact.sh` | — |
| Clean-clone audit (fresh clone, venv, tests, smoke) | `./scripts/clean_clone_audit.sh` | temp dir |

Suite definitions, metrics, and data provenance are in
[experiments/EVALUATION.md](experiments/EVALUATION.md). Every frozen campaign
directory carries a `MANIFEST.json` (`scripts/make_manifest.py`): SHA-256 of each
file, the run-time environment record, the producing command and seeds, and, for
runs since v1.7, the git commit and working-tree state, dependency versions, host,
and container image ids and digests. Manifests of campaigns run before v1.7 are
retroactive (`scripts/write_retro_manifests.sh`) and say what was not recorded at
run time.

## Repository

The repository is published at <https://github.com/ProSoDiAC/LD1-execution-gap-xair>
as a single snapshot of the code, data, and documents behind the paper.
`journal/` (the manuscript) is in `.gitignore`, and `clean_clone_audit.sh`
fails if it is ever tracked.

## License

Apache-2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE). Citation metadata: [CITATION.cff](CITATION.cff).
