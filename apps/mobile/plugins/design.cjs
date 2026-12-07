const fs = require('node:fs');
const path = require('node:path');
const { withXcodeProject } = require('expo/config-plugins');

// Compiles the SF Symbol and other native design views the Mac host shares into the app target.
module.exports = function design(config) {
  return withXcodeProject(config, (result) => {
    const stamp = path.join(
      result.modRequest.platformProjectRoot,
      'UnwiredMail.xcworkspace/.unwired-build-fingerprint',
    );
    fs.rmSync(stamp, { force: true });
    const project = result.modResults;
    const destination = path.join(
      result.modRequest.platformProjectRoot,
      'Design',
    );
    fs.mkdirSync(destination, { recursive: true });
    for (const name of [
      'UnwiredBridgeValues.h',
      'UnwiredDesign.m',
      'UnwiredTextStorageObservers.m',
    ]) {
      fs.copyFileSync(
        path.resolve(
          result.modRequest.projectRoot,
          '../../native/design',
          name,
        ),
        path.join(destination, name),
      );
      const relative = `Design/${name}`;
      // UnwiredDesign.m imports the header beside it.
      if (!name.endsWith('.h') && !project.hasFile(relative)) {
        project.addSourceFile(
          relative,
          { target: project.getFirstTarget().uuid },
          project.getFirstProject().firstProject.mainGroup,
        );
      }
    }
    return result;
  });
};
