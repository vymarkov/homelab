import type {
  BackstageCredentials,
  LoggerService,
} from '@backstage/backend-plugin-api';
import type { Config } from '@backstage/config';
import type { CatalogService } from '@backstage/plugin-catalog-node';
import { TtlCache } from './cache';
import { gitRepoQueryValues, repoFromEntity } from './repo';
import type { WorkspaceItem, WorkspacesResponse } from './types';

const CODER_TIMEOUT_MS = 3000;
const EMAIL_TTL_MS = 10 * 60 * 1000;
const NO_USER_TTL_MS = 60 * 1000;

type FetchLike = (
  input: string,
  init: { headers: Record<string, string>; signal: AbortSignal },
) => Promise<Response>;

type CoderUser = { username: string; email?: string };
type CoderWorkspace = {
  id: string;
  name: string;
  owner_name?: string;
  template_display_name?: string;
  outdated?: boolean;
  last_used_at?: string;
  latest_build?: { status?: string };
};

type UsernameLookup =
  | { kind: 'ok'; username: string }
  | { kind: 'no-coder-user' }
  | { kind: 'ambiguous' };

export class CoderHttpError extends Error {
  constructor(readonly status: number) {
    super(`Coder HTTP ${status}`);
  }
}

export class CoderWorkspacesService {
  readonly enabled: boolean;
  private readonly baseUrl: string;
  private readonly token: string;
  private readonly externalUrl: string;
  private readonly statuses: string[];
  private readonly sourceLocationFallback: boolean;
  private readonly listCache: TtlCache<WorkspacesResponse>;
  private readonly userCache: TtlCache<UsernameLookup>;
  private readonly fetchImpl: FetchLike;

  constructor(
    private readonly opts: {
      config: Config;
      logger: LoggerService;
      catalog: CatalogService;
      fetch?: FetchLike;
    },
  ) {
    const cfg = opts.config.getOptionalConfig('coder');
    this.baseUrl = (cfg?.getOptionalString('baseUrl') ?? '').replace(
      /\/+$/,
      '',
    );
    this.token = cfg?.getOptionalString('token') ?? '';
    this.externalUrl = (
      cfg?.getOptionalString('externalUrl') ?? this.baseUrl
    ).replace(/\/+$/, '');
    this.statuses = cfg?.getOptionalStringArray('workspaces.statuses') ?? [
      'running',
    ];
    const listTtlSec =
      cfg?.getOptionalNumber('workspaces.cacheTtlSeconds') ?? 30;
    this.sourceLocationFallback =
      cfg?.getOptionalBoolean('workspaces.sourceLocationFallback') ?? false;
    this.enabled = Boolean(this.baseUrl && this.token);
    this.listCache = new TtlCache(listTtlSec * 1000);
    this.userCache = new TtlCache(EMAIL_TTL_MS);
    this.fetchImpl = opts.fetch ?? ((input, init) => fetch(input, init));
  }

  async listForRequest(args: {
    entityRef: string;
    userEntityRef: string;
    credentials: BackstageCredentials;
  }): Promise<WorkspacesResponse> {
    if (!this.enabled) {
      return { state: 'disabled' };
    }

    const userEntity = await this.opts.catalog.getEntityByRef(
      args.userEntityRef,
      { credentials: args.credentials },
    );
    const email = (
      userEntity?.spec as { profile?: { email?: string } } | undefined
    )?.profile?.email;
    if (!email) {
      return { state: 'no-email' };
    }

    const entity = await this.opts.catalog.getEntityByRef(args.entityRef, {
      credentials: args.credentials,
    });
    if (!entity) {
      return { state: 'ok', workspaces: [] };
    }
    const repo = repoFromEntity(entity, this.sourceLocationFallback);
    if (!repo) {
      return { state: 'ok', workspaces: [] };
    }

    try {
      const mapped = await this.lookupUsername(email);
      if (mapped.kind === 'no-coder-user') {
        return { state: 'no-coder-user', email };
      }
      if (mapped.kind === 'ambiguous') {
        this.opts.logger.error(
          `Coder email lookup for ${email} returned multiple users`,
        );
        return { state: 'unavailable' };
      }
      return await this.listWorkspaces(mapped.username, repo);
    } catch (e) {
      return this.mapError(e);
    }
  }

  // Exported for tests.
  buildWorkspaceQuery(username: string, repo: string, withStatus: boolean) {
    const [plain, withGit] = gitRepoQueryValues(repo);
    const parts = [`owner:${username}`];
    if (withStatus && this.statuses.length === 1) {
      parts.push(`status:${this.statuses[0]}`);
    }
    parts.push(`param:"git_repo=${plain}"`, `param:"git_repo=${withGit}"`);
    return parts.join(' ');
  }

  private async lookupUsername(email: string): Promise<UsernameLookup> {
    return this.userCache.getOrLoadTtl(
      `email:${email.toLowerCase()}`,
      async () => {
        const q = `email:"${email}"`;
        const data = await this.coderGet<{ users?: CoderUser[] }>(
          `/api/v2/users?q=${encodeURIComponent(q)}`,
        );
        const users = data.users ?? [];
        if (users.length === 0) {
          return {
            value: { kind: 'no-coder-user' as const },
            ttlMs: NO_USER_TTL_MS,
          };
        }
        if (users.length > 1) {
          return { value: { kind: 'ambiguous' as const }, ttlMs: null };
        }
        return {
          value: { kind: 'ok' as const, username: users[0].username },
          ttlMs: EMAIL_TTL_MS,
        };
      },
    );
  }

  private async listWorkspaces(
    username: string,
    repo: string,
  ): Promise<WorkspacesResponse> {
    const key = `${username}|${repo}|${this.statuses.join(',')}`;
    return this.listCache.getOrLoad(key, async () => {
      const wantStopped = this.statuses.includes('stopped');
      const q = this.buildWorkspaceQuery(username, repo, !wantStopped);
      const data = await this.coderGet<{ workspaces?: CoderWorkspace[] }>(
        `/api/v2/workspaces?q=${encodeURIComponent(q)}`,
      );
      const all = data.workspaces ?? [];
      const running = all.filter(
        w => (w.latest_build?.status ?? '').toLowerCase() === 'running',
      );
      const workspaces = running.map(w => this.toItem(w, username));
      if (!wantStopped) {
        return { state: 'ok' as const, workspaces };
      }
      const stoppedCount = all.filter(
        w => (w.latest_build?.status ?? '').toLowerCase() === 'stopped',
      ).length;
      return { state: 'ok' as const, workspaces, stoppedCount };
    });
  }

  private toItem(w: CoderWorkspace, fallbackOwner: string): WorkspaceItem {
    const owner = w.owner_name || fallbackOwner;
    return {
      name: w.name,
      owner,
      templateDisplayName: w.template_display_name || '',
      outdated: Boolean(w.outdated),
      lastUsedAt: w.last_used_at,
      url: `${this.externalUrl}/@${owner}/${w.name}`,
    };
  }

  private async coderGet<T>(path: string): Promise<T> {
    const url = `${this.baseUrl}${path}`;
    let res: Response;
    try {
      res = await this.fetchImpl(url, {
        headers: {
          Accept: 'application/json',
          'Coder-Session-Token': this.token,
        },
        signal: AbortSignal.timeout(CODER_TIMEOUT_MS),
      });
    } catch (e) {
      this.opts.logger.warn(`Coder request failed: ${path}: ${e}`);
      throw new CoderHttpError(0);
    }
    if (res.status === 401) {
      this.opts.logger.error(
        'Coder token invalid — rotate backstage_coder_token (ADR-024 runbook)',
      );
      throw new CoderHttpError(401);
    }
    if (res.status === 403) {
      this.opts.logger.error(
        'Coder token forbidden — check workspace:read user:read scope (ADR-024)',
      );
      throw new CoderHttpError(403);
    }
    if (!res.ok) {
      this.opts.logger.warn(`Coder HTTP ${res.status} for ${path}`);
      throw new CoderHttpError(res.status);
    }
    return (await res.json()) as T;
  }

  private mapError(e: unknown): WorkspacesResponse {
    if (e instanceof CoderHttpError) {
      if (e.status === 401) {
        return { state: 'unauthorized' };
      }
      if (e.status === 403) {
        return { state: 'forbidden' };
      }
    }
    return { state: 'unavailable' };
  }
}
