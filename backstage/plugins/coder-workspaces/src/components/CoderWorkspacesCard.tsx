import { stringifyEntityRef } from '@backstage/catalog-model';
import {
  InfoCard,
  Link,
  Progress,
  StatusError,
} from '@backstage/core-components';
import {
  discoveryApiRef,
  fetchApiRef,
  useApi,
} from '@backstage/core-plugin-api';
import { useEntity } from '@backstage/plugin-catalog-react';
import { Button, Chip, Typography } from '@material-ui/core';
import { useCallback, useEffect, useState } from 'react';
import type { WorkspacesResponse } from '../types';

type View = 'loading' | WorkspacesResponse | { state: 'error' };

function openInCoderHref(entity: {
  metadata: { links?: { title?: string; url?: string }[] };
}): string | undefined {
  return entity.metadata.links?.find(l => l.title === 'Open in Coder')?.url;
}

export const CoderWorkspacesCard = () => {
  const { entity } = useEntity();
  const discoveryApi = useApi(discoveryApiRef);
  const fetchApi = useApi(fetchApiRef);
  const [view, setView] = useState<View>('loading');

  const load = useCallback(async () => {
    setView('loading');
    try {
      const base = await discoveryApi.getBaseUrl('coder-workspaces');
      const ref = stringifyEntityRef(entity);
      const res = await fetchApi.fetch(
        `${base}/v1/workspaces?entityRef=${encodeURIComponent(ref)}`,
      );
      const json = (await res.json()) as WorkspacesResponse;
      setView(json);
    } catch {
      setView({ state: 'error' });
    }
  }, [discoveryApi, fetchApi, entity]);

  useEffect(() => {
    load();
  }, [load]);

  if (view === 'loading') {
    return (
      <InfoCard title="Coder workspaces">
        <Progress />
      </InfoCard>
    );
  }

  if (view.state === 'disabled') {
    return null;
  }

  const createUrl = openInCoderHref(entity);
  const createLink = createUrl ? (
    <Button color="primary" href={createUrl} component="a">
      Open in Coder
    </Button>
  ) : null;

  if (view.state === 'unavailable' || view.state === 'error') {
    return (
      <InfoCard title="Coder workspaces">
        <Typography>Coder unreachable</Typography>
        <Button onClick={load}>Retry</Button>
      </InfoCard>
    );
  }

  if (view.state === 'unauthorized' || view.state === 'forbidden') {
    return (
      <InfoCard title="Coder workspaces">
        <StatusError>Coder token invalid — see ADR-024 runbook</StatusError>
      </InfoCard>
    );
  }

  if (view.state === 'no-email') {
    return (
      <InfoCard title="Coder workspaces">
        <Typography>
          Signed-in user has no email on the catalog User.
        </Typography>
      </InfoCard>
    );
  }

  if (view.state === 'no-coder-user') {
    return (
      <InfoCard title="Coder workspaces">
        <Typography>No Coder account for {view.email}</Typography>
        {createLink}
      </InfoCard>
    );
  }

  const { workspaces, stoppedCount } = view;
  return (
    <InfoCard title="Coder workspaces">
      {workspaces.length === 0 ? (
        <Typography>No running workspaces</Typography>
      ) : (
        <ul>
          {workspaces.map(w => (
            <li key={`${w.owner}/${w.name}`}>
              <Link to={w.url}>{w.name}</Link>
              {w.templateDisplayName ? ` · ${w.templateDisplayName}` : ''}
              {w.outdated ? (
                <Chip size="small" label="outdated" style={{ marginLeft: 8 }} />
              ) : null}
              {w.lastUsedAt ? (
                <Typography variant="caption" display="block">
                  Last used {new Date(w.lastUsedAt).toLocaleString()}
                </Typography>
              ) : null}
            </li>
          ))}
        </ul>
      )}
      {typeof stoppedCount === 'number' && stoppedCount > 0 ? (
        <Typography variant="body2">+{stoppedCount} stopped</Typography>
      ) : null}
      {createLink}
    </InfoCard>
  );
};
