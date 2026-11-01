import { ConfigReader } from '@backstage/config';
import { CoderWorkspacesService } from './service';

function logger() {
  return {
    info: jest.fn(),
    warn: jest.fn(),
    error: jest.fn(),
    debug: jest.fn(),
    child: () => logger(),
  } as any;
}

function jsonResponse(status: number, body: unknown): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
  } as Response;
}

function makeService(opts: {
  fetch: jest.Mock;
  catalog: { getEntityByRef: jest.Mock };
  extraConfig?: object;
}) {
  return new CoderWorkspacesService({
    config: new ConfigReader({
      coder: {
        baseUrl: 'http://coder.coder.svc.cluster.local',
        token: 'test-token',
        externalUrl: 'https://coder.example.ts.net',
        workspaces: { cacheTtlSeconds: 30, ...(opts.extraConfig ?? {}) },
      },
    }),
    logger: logger(),
    catalog: opts.catalog as any,
    fetch: opts.fetch,
  });
}

const component = {
  apiVersion: 'backstage.io/v1alpha1',
  kind: 'Component',
  metadata: {
    name: 'k8s-homelab',
    annotations: {
      'coder.com/git-repo': 'https://github.com/vymarkov/k8s-homelab.git',
    },
  },
  spec: {},
};

const user = {
  apiVersion: 'backstage.io/v1alpha1',
  kind: 'User',
  metadata: { name: 'vymarkov' },
  spec: { profile: { email: 'vitaly@lazyorange.xyz' } },
};

describe('CoderWorkspacesService', () => {
  const credentials = {} as any;

  it('returns disabled when baseUrl or token is missing', async () => {
    const svc = new CoderWorkspacesService({
      config: new ConfigReader({}),
      logger: logger(),
      catalog: { getEntityByRef: jest.fn() } as any,
      fetch: jest.fn(),
    });
    expect(svc.enabled).toBe(false);
    expect(
      await svc.listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'disabled' });
  });

  it('maps user by exact email query and filters running workspaces', async () => {
    const fetch = jest.fn(async (url: string, _init?: unknown) => {
      if (url.includes('/api/v2/users')) {
        return jsonResponse(200, { users: [{ username: 'vitaly' }] });
      }
      return jsonResponse(200, {
        workspaces: [
          {
            id: '1',
            name: 'lab',
            owner_name: 'vitaly',
            template_display_name: 'kubernetes',
            outdated: true,
            last_used_at: '2026-10-28T00:00:00Z',
            latest_build: { status: 'running' },
          },
        ],
      });
    });
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const svc = makeService({ fetch, catalog });
    const res = await svc.listForRequest({
      entityRef: 'component:default/k8s-homelab',
      userEntityRef: 'user:default/vymarkov',
      credentials,
    });
    expect(res).toEqual({
      state: 'ok',
      workspaces: [
        {
          name: 'lab',
          owner: 'vitaly',
          templateDisplayName: 'kubernetes',
          outdated: true,
          lastUsedAt: '2026-10-28T00:00:00Z',
          url: 'https://coder.example.ts.net/@vitaly/lab',
        },
      ],
    });
    expect(
      fetch.mock.calls.some(
        (c: unknown[]) =>
          (c[1] as { headers?: Record<string, string> })?.headers?.[
            'Coder-Session-Token'
          ] === 'test-token',
      ),
    ).toBe(true);
    const userUrl = String(fetch.mock.calls[0][0]);
    const wsUrl = String(fetch.mock.calls[1][0]);
    expect(userUrl).toContain(
      encodeURIComponent('email:"vitaly@lazyorange.xyz"'),
    );
    const q = decodeURIComponent(wsUrl.split('q=')[1] ?? '');
    expect(q).toContain('owner:vitaly');
    expect(q).toContain('status:running');
    expect(q).toContain(
      'param:"git_repo=https://github.com/vymarkov/k8s-homelab"',
    );
    expect(q).toContain(
      'param:"git_repo=https://github.com/vymarkov/k8s-homelab.git"',
    );
  });

  it('does not send the token in the response body', async () => {
    const fetch = jest.fn(async (url: string) => {
      if (url.includes('/users')) {
        return jsonResponse(200, { users: [{ username: 'vitaly' }] });
      }
      return jsonResponse(200, { workspaces: [] });
    });
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const res = await makeService({ fetch, catalog }).listForRequest({
      entityRef: 'component:default/k8s-homelab',
      userEntityRef: 'user:default/vymarkov',
      credentials,
    });
    expect(JSON.stringify(res)).not.toContain('test-token');
  });

  it('returns no-coder-user when email lookup is empty', async () => {
    const fetch = jest.fn(async () => jsonResponse(200, { users: [] }));
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    expect(
      await makeService({ fetch, catalog }).listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'no-coder-user', email: 'vitaly@lazyorange.xyz' });
  });

  it('returns no-email when the user entity has none', async () => {
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:')
          ? { ...user, spec: { profile: {} } }
          : component,
      ),
    };
    expect(
      await makeService({ fetch: jest.fn(), catalog }).listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'no-email' });
  });

  it('maps 401 and 403', async () => {
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const unauth = makeService({
      fetch: jest.fn(async () => jsonResponse(401, {})),
      catalog,
    });
    expect(
      await unauth.listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'unauthorized' });

    const forbidden = makeService({
      fetch: jest.fn(async () => jsonResponse(403, {})),
      catalog,
    });
    expect(
      await forbidden.listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'forbidden' });
  });

  it('maps fetch failures to unavailable', async () => {
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const svc = makeService({
      fetch: jest.fn(async () => {
        throw new Error('connect ECONNREFUSED');
      }),
      catalog,
    });
    expect(
      await svc.listForRequest({
        entityRef: 'component:default/k8s-homelab',
        userEntityRef: 'user:default/vymarkov',
        credentials,
      }),
    ).toEqual({ state: 'unavailable' });
  });

  it('caches email lookup and workspace list; not errors', async () => {
    let userCalls = 0;
    let wsCalls = 0;
    const fetch = jest.fn(async (url: string) => {
      if (url.includes('/users')) {
        userCalls += 1;
        return jsonResponse(200, { users: [{ username: 'vitaly' }] });
      }
      wsCalls += 1;
      return jsonResponse(200, { workspaces: [] });
    });
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const svc = makeService({ fetch, catalog });
    const req = {
      entityRef: 'component:default/k8s-homelab',
      userEntityRef: 'user:default/vymarkov',
      credentials,
    };
    await svc.listForRequest(req);
    await svc.listForRequest(req);
    expect(userCalls).toBe(1);
    expect(wsCalls).toBe(1);

    const errFetch = jest.fn(async () => jsonResponse(401, {}));
    const errSvc = makeService({ fetch: errFetch, catalog });
    await errSvc.listForRequest(req);
    await errSvc.listForRequest(req);
    expect(errFetch).toHaveBeenCalledTimes(2);
  });

  it('counts stopped when statuses include stopped', async () => {
    const fetch = jest.fn(async (url: string) => {
      if (url.includes('/users')) {
        return jsonResponse(200, { users: [{ username: 'vitaly' }] });
      }
      return jsonResponse(200, {
        workspaces: [
          {
            id: '1',
            name: 'on',
            owner_name: 'vitaly',
            latest_build: { status: 'running' },
          },
          {
            id: '2',
            name: 'off',
            owner_name: 'vitaly',
            latest_build: { status: 'stopped' },
          },
        ],
      });
    });
    const catalog = {
      getEntityByRef: jest.fn(async (ref: string) =>
        ref.startsWith('user:') ? user : component,
      ),
    };
    const res = await makeService({
      fetch,
      catalog,
      extraConfig: { statuses: ['running', 'stopped'] },
    }).listForRequest({
      entityRef: 'component:default/k8s-homelab',
      userEntityRef: 'user:default/vymarkov',
      credentials,
    });
    expect(res).toMatchObject({
      state: 'ok',
      stoppedCount: 1,
      workspaces: [{ name: 'on' }],
    });
    const wsUrl = String(
      fetch.mock.calls.find((c: unknown[]) =>
        String(c[0]).includes('/workspaces'),
      )?.[0],
    );
    expect(decodeURIComponent(wsUrl.split('q=')[1] ?? '')).not.toContain(
      'status:running',
    );
  });

  it('quotes both git_repo forms in the workspace query', () => {
    const svc = makeService({
      fetch: jest.fn(),
      catalog: { getEntityByRef: jest.fn() },
    });
    expect(
      svc.buildWorkspaceQuery(
        'vitaly',
        'https://github.com/vymarkov/k8s-homelab',
        true,
      ),
    ).toBe(
      'owner:vitaly status:running param:"git_repo=https://github.com/vymarkov/k8s-homelab" param:"git_repo=https://github.com/vymarkov/k8s-homelab.git"',
    );
  });
});
