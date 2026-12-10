import {
  coreServices,
  createBackendPlugin,
} from '@backstage/backend-plugin-api';
import { catalogServiceRef } from '@backstage/plugin-catalog-node';
import { createRouter } from './router';
import { CoderWorkspacesService } from './service';

export const coderWorkspacesPlugin = createBackendPlugin({
  pluginId: 'coder-workspaces',
  register(env) {
    env.registerInit({
      deps: {
        logger: coreServices.logger,
        config: coreServices.rootConfig,
        httpRouter: coreServices.httpRouter,
        httpAuth: coreServices.httpAuth,
        catalog: catalogServiceRef,
      },
      async init({ logger, config, httpRouter, httpAuth, catalog }) {
        const service = new CoderWorkspacesService({
          config,
          logger,
          catalog,
        });
        if (!service.enabled) {
          logger.info(
            'Coder workspaces plugin disabled (no coder.baseUrl or token)',
          );
        }
        httpRouter.use(await createRouter({ httpAuth, service }));
      },
    });
  },
});
