const path = require('node:path');
const { buildPage } = require('@private-email/draft-editor/build');
const { seedResolver } = require('../../scripts/mock-mail-build.cjs');
const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');

const macos = path.dirname(require.resolve('react-native-macos/package.json'));
const react = path.dirname(require.resolve('react/package.json'));
const resolveSeed = seedResolver(buildPage);

module.exports = mergeConfig(getDefaultConfig(__dirname), {
  watchFolders: [path.resolve(__dirname, '../..')],
  transformer: { enableBabelRuntime: false },
  serializer: {
    getModulesRunBeforeMainModule: () => [
      path.join(macos, 'Libraries/Core/InitializeCore.js'),
    ],
  },
  resolver: {
    platforms: ['macos'],
    resolveRequest(context, moduleName, platform) {
      if (
        moduleName === 'react-native' ||
        moduleName.startsWith('react-native/')
      ) {
        return context.resolveRequest(
          context,
          moduleName.replace(/^react-native/u, macos),
          platform,
        );
      }
      if (moduleName === 'react' || moduleName.startsWith('react/')) {
        return context.resolveRequest(
          context,
          moduleName.replace(/^react/u, react),
          platform,
        );
      }
      return resolveSeed(context, moduleName, platform);
    },
  },
});
