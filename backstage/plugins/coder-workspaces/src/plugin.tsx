import { createFrontendPlugin } from '@backstage/frontend-plugin-api';
import { EntityCardBlueprint } from '@backstage/plugin-catalog-react/alpha';

export const coderWorkspacesPlugin = createFrontendPlugin({
  pluginId: 'coder-workspaces',
  extensions: [
    EntityCardBlueprint.make({
      name: 'workspaces',
      params: {
        filter: entity =>
          Boolean(
            entity.metadata.annotations?.['coder.com/git-repo'] ||
              entity.metadata.annotations?.['github.com/project-slug'],
          ),
        loader: () =>
          import('./components/CoderWorkspacesCard').then(m => (
            <m.CoderWorkspacesCard />
          )),
      },
    }),
  ],
});
