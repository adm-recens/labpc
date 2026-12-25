# Baked third-party skills

These skill sets are vendored into the devbox image under `/opt/opencode/skills/`
so the container never depends on the host's `~/.config/opencode` directory.

| Directory | Source | Revision | License | Included |
|-----------|--------|----------|---------|----------|
| `engineering/` | https://github.com/addyosmani/agent-skills | `702dac3bb2282d8c88c003acb15070e21331cd08` | MIT (`LICENSE-engineering-MIT.txt`) | 18 curated engineering skills |
| `ponytail/` | https://github.com/DietrichGebert/ponytail | `0403c4d` | MIT (`LICENSE-ponytail-MIT.txt`) | 6 skills |
| `ui/` | https://github.com/nexu-io/open-design | `d5d9a76` | Apache-2.0 (`LICENSE-open-design-Apache-2.0.txt`) | 13 curated substantive UI/design skills |
| `ui/ui-ux-pro-max/` | https://github.com/nextlevelbuilder/ui-ux-pro-max-skill | `320c80e692ff2a57f8a6ad53d3b300f57d0acc38` | MIT (`LICENSE-ui-ux-pro-max-MIT.txt`) | full skill (SKILL.md, data, scripts, references) |
| superpowers (npm package, not copied here) | https://github.com/obra/superpowers | `v7.1.0` | MIT (`LICENSE-superpowers-MIT.txt`) | 15 skills + opencode plugin |

Engineering skills: planning-and-task-breakdown, spec-driven-development,
incremental-implementation, test-driven-development,
debugging-and-error-recovery, code-review-and-quality, code-simplification,
api-and-interface-design, security-and-hardening, frontend-ui-engineering,
ci-cd-and-automation, observability-and-instrumentation,
performance-optimization, documentation-and-adrs, deprecation-and-migration,
git-workflow-and-versioning, shipping-and-launch, context-engineering.

Ponytail skills: ponytail, ponytail-audit, ponytail-debt, ponytail-gain,
ponytail-help, ponytail-review.

Curated UI skills: frontend-design, redesign-skill, impeccable-design-polish,
stitch-skill, minimalist-skill, brutalist-skill, taste-skill, design-brief,
soft-skill, gpt-tasteskill, emilkowalski-motion, image-to-code-skill, brandkit,
plus the full ui-ux-pro-max skill.
