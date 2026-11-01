import { gitRepoQueryValues, normalizeGitRepo, repoFromEntity } from './repo';

describe('normalizeGitRepo', () => {
  it('strips url: prefix, tree suffix, trailing slash and .git', () => {
    expect(
      normalizeGitRepo(
        'url:https://github.com/vymarkov/k8s-homelab/tree/master/',
      ),
    ).toBe('https://github.com/vymarkov/k8s-homelab');
  });

  it('converts ssh and http, lower-cases', () => {
    expect(normalizeGitRepo('git@github.com:Vymarkov/K8s-Homelab.git')).toBe(
      'https://github.com/vymarkov/k8s-homelab',
    );
    expect(normalizeGitRepo('http://github.com/vymarkov/k8s-homelab.git')).toBe(
      'https://github.com/vymarkov/k8s-homelab',
    );
  });

  it('strips blob suffix', () => {
    expect(
      normalizeGitRepo(
        'https://github.com/vymarkov/k8s-homelab/blob/master/catalog-info.yaml',
      ),
    ).toBe('https://github.com/vymarkov/k8s-homelab');
  });
});

describe('gitRepoQueryValues', () => {
  it('returns both forms', () => {
    expect(
      gitRepoQueryValues('https://github.com/vymarkov/k8s-homelab'),
    ).toEqual([
      'https://github.com/vymarkov/k8s-homelab',
      'https://github.com/vymarkov/k8s-homelab.git',
    ]);
  });
});

describe('repoFromEntity', () => {
  const base = {
    apiVersion: 'backstage.io/v1alpha1',
    kind: 'Component',
    metadata: { name: 'x' },
    spec: {},
  };

  it('prefers coder.com/git-repo', () => {
    expect(
      repoFromEntity(
        {
          ...base,
          metadata: {
            name: 'x',
            annotations: {
              'coder.com/git-repo': 'https://github.com/acme/app.git',
              'github.com/project-slug': 'other/slug',
            },
          },
        },
        true,
      ),
    ).toBe('https://github.com/acme/app');
  });

  it('falls back to github.com/project-slug', () => {
    expect(
      repoFromEntity(
        {
          ...base,
          metadata: {
            name: 'x',
            annotations: { 'github.com/project-slug': 'acme/app' },
          },
        },
        false,
      ),
    ).toBe('https://github.com/acme/app');
  });

  it('ignores source-location unless opted in', () => {
    const entity = {
      ...base,
      metadata: {
        name: 'atuin',
        annotations: {
          'backstage.io/source-location':
            'url:https://github.com/vymarkov/k8s-homelab/tree/master/',
        },
      },
    };
    expect(repoFromEntity(entity, false)).toBeUndefined();
    expect(repoFromEntity(entity, true)).toBe(
      'https://github.com/vymarkov/k8s-homelab',
    );
  });
});
