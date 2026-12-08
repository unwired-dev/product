const { configure } = require('@testing-library/react-native');

// Parallel Jest workers and concurrent Turbo tasks contend for CPU on CI runners, so
// give waitFor/findBy enough headroom to match jest.config.cjs's testTimeout.
configure({ asyncUtilTimeout: 5000 });
