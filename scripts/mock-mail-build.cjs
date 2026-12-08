const path = require('node:path');

const Schema = require('effect/Schema');

const { build } = Schema.decodeSync(
  Schema.Struct({ build: Schema.Array(Schema.NonEmptyString) }),
)(require('./mock-mail-scenarios.json'));

const scenario = process.env.UNWIRED_MOCK_SCENARIO;
if (scenario && !Schema.is(Schema.Literals(build))(scenario)) {
  throw new Error('Unknown Mock Mail Session scenario');
}

const testing = (source) =>
  path.resolve(__dirname, `../packages/mail-core/src/testing/${source}.ts`);
// Registration scenarios keep production JavaScript apart from the synthetic layers that answer
// the native vault's provider and backend requests, and the evaluation editor page.
const seeded = scenario && !scenario.startsWith('registration-');
const relayed = scenario?.startsWith('registration-');
// `buildPage` comes from the app's Metro config, which depends on `@private-email/draft-editor`.
const seedResolver = (buildPage) => {
  const substitutes = {
    ...(seeded && {
      '@private-email/mail-core/registration-mode':
        testing('registration-mode'),
      // The assistance qualification reuses the persistence journey's mailbox.
      '@private-email/mail-core/inbox-seed': testing(
        scenario === 'assistance-qualification'
          ? 'open-read-relaunch'
          : scenario,
      ),
    }),
    ...(scenario === 'assistance-qualification' && {
      '@private-email/mail-core/assistance-qualification': testing(
        'assistance-qualification',
      ),
    }),
    ...(relayed && {
      '@private-email/mail-core/synthetic-registration': testing(
        'synthetic-registration',
      ),
    }),
    // Built before Metro crawls, so the substitute exists in its file map.
    ...(scenario === 'registration-draft-editor' && {
      '@private-email/draft-editor/page': buildPage(),
    }),
    // Every Mock Mail Session build also offers the German test catalog, which its native build bundles.
    ...(scenario && {
      './shipped-catalogs.ts': path.resolve(
        __dirname,
        '../packages/localization/src/testing/catalogs.ts',
      ),
    }),
  };
  return (context, moduleName, platform) => {
    const filePath = substitutes[moduleName];
    return filePath
      ? { type: 'sourceFile', filePath }
      : context.resolveRequest(context, moduleName, platform);
  };
};

module.exports = { scenario, seedResolver };
