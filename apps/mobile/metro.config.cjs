const { getDefaultConfig } = require('expo/metro-config');
const { buildPage } = require('@private-email/draft-editor/build');
const { seedResolver } = require('../../scripts/mock-mail-build.cjs');

const config = getDefaultConfig(__dirname);
config.resolver.resolveRequest = seedResolver(buildPage);
module.exports = config;
