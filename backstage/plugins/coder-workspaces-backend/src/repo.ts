import type { Entity } from '@backstage/catalog-model';

const TREE_OR_BLOB = /\/(?:tree|blob)\/[^/]+(?:\/.*)?$/;

/** Lower-case https URL without trailing slash or .git (ADR-024 §5). */
export function normalizeGitRepo(input: string): string {
  let s = input.trim();
  if (s.toLowerCase().startsWith('url:')) {
    s = s.slice(4);
  }
  s = s.replace(/^git@github\.com:/i, 'https://github.com/');
  s = s.replace(/^ssh:\/\/git@github\.com\//i, 'https://github.com/');
  if (s.toLowerCase().startsWith('http://')) {
    s = `https://${s.slice('http://'.length)}`;
  }
  s = s.replace(TREE_OR_BLOB, '');
  s = s.toLowerCase();
  s = s.replace(/\/+$/, '');
  s = s.replace(/\.git$/, '');
  return s;
}

export function gitRepoQueryValues(normalized: string): [string, string] {
  return [normalized, `${normalized}.git`];
}

export function repoFromEntity(
  entity: Entity,
  sourceLocationFallback: boolean,
): string | undefined {
  const ann = entity.metadata.annotations ?? {};
  const explicit = ann['coder.com/git-repo'];
  if (explicit) {
    return normalizeGitRepo(explicit);
  }
  const slug = ann['github.com/project-slug'];
  if (slug) {
    return normalizeGitRepo(`https://github.com/${slug}`);
  }
  if (sourceLocationFallback) {
    const loc = ann['backstage.io/source-location'];
    if (loc) {
      return normalizeGitRepo(loc);
    }
  }
  return undefined;
}
