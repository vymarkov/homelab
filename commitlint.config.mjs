// ADR-032: Conventional Commits on every non-merge commit.
// Explicit conventionalcommits parser so feat!: / BREAKING CHANGE: keep
// working even if @commitlint/config-conventional drops that preset.
export default {
  extends: ["@commitlint/config-conventional"],
  parserPreset: "conventional-changelog-conventionalcommits",
  defaultIgnores: true,
  // GitHub "Merge pull request #N" is ignored by defaultIgnores.
  // This repo also uses "Merge PR #N: …" merge subjects.
  ignores: [(message) => /^Merge PR #\d+/i.test(message.split("\n")[0])],
  rules: {
    // Existing bodies/footers wrap past 100 chars.
    "body-max-line-length": [0],
    "footer-max-line-length": [0],
    // Subjects include ADR-032 / ticket refs (uppercase), which fail the default case rule.
    "subject-case": [0],
  },
};
