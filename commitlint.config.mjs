// ADR-032: Conventional Commits on every non-merge commit.
// Parser matches semantic-release's conventionalcommits preset (feat!: / BREAKING CHANGE:).
export default {
  extends: ["@commitlint/config-conventional"],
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
