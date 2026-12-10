import { createApp } from '@backstage/frontend-defaults';
import catalogPlugin from '@backstage/plugin-catalog/alpha';
import kubernetesPlugin from '@backstage/plugin-kubernetes/alpha';
import argocdPlugin from '@backstage-community/plugin-argocd';
import coderWorkspacesPlugin from '@internal/plugin-coder-workspaces';
import { navModule } from './modules/nav';
import { authModule } from './modules/auth';

export default createApp({
  features: [
    catalogPlugin,
    kubernetesPlugin,
    argocdPlugin,
    coderWorkspacesPlugin,
    navModule,
    authModule,
  ],
});
