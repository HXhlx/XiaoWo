# GitHub Workflow Agent Guide

These rules apply to GitHub Actions workflows and custom actions under `.github/`.

## Scope

This fork ships client applications only: the Flutter app, the macOS and Windows
desktop apps, and the optional in-process Dart backend the mobile app can host.
There is no server to build, deploy or roll back from this repository, so the
backend deploy, Cloud Run, GKE/Helm, Firestore index and traffic-promotion rules
that used to live here no longer apply.

## Workflow hygiene

- When a workflow mutates a persistent remote resource (a release pointer, a
  store promotion, a hosted artifact), give it a workflow-level concurrency
  group scoped to the exact target and logical environment. Manual and
  automatic entry points for the same target must resolve to the same group.
- Use `cancel-in-progress: false` for anything that mutates remote state, so a
  newer run cannot interrupt a staged validation or promotion.
- GitHub concurrency is serialization, not a FIFO queue: only one pending run
  is retained and ordering is not guaranteed. Release workflows must not assume
  that every intermediate commit will run.
- Prefer immutable identifiers (tags, SHAs) over mutable ones for anything a
  later workflow has to reproduce.
- When editing workflows, keep `actionlint` coverage in CI so YAML and GitHub
  expression mistakes fail before merge.
- Register every deterministic check in `.github/checks-manifest.yaml` rather
  than hardcoding it in workflow YAML; `.github/scripts/run_checks.py` is the
  single executor.
