const subpath = /^@?effect\//u;

function isNamespaceImport(node) {
  return (
    node.specifiers.length === 1 &&
    node.specifiers[0].type === 'ImportNamespaceSpecifier'
  );
}

export default {
  meta: { name: 'effect-imports' },
  rules: {
    'namespace-imports': {
      meta: {
        type: 'suggestion',
        schema: [],
        messages: {
          namespace:
            'Use a namespace import: import * as Module from the Effect module subpath.',
          reexport:
            'Re-export an Effect module as a namespace: export * as Module from the Effect module subpath.',
          barrel:
            'Import an Effect module subpath, for example: import * as Effect from "effect/Effect".',
        },
      },
      create(context) {
        return {
          ImportDeclaration(node) {
            const source = node.source.value;
            if (source === 'effect') {
              context.report({ node, messageId: 'barrel' });
            } else if (subpath.test(source) && !isNamespaceImport(node)) {
              context.report({ node, messageId: 'namespace' });
            }
          },
          // A dynamic import of a subpath resolves to its namespace already.
          ImportExpression(node) {
            if (node.source.value === 'effect') {
              context.report({ node, messageId: 'barrel' });
            }
          },
          ExportNamedDeclaration(node) {
            const source = node.source?.value;
            if (source === 'effect') {
              context.report({ node, messageId: 'barrel' });
            } else if (source !== undefined && subpath.test(source)) {
              context.report({ node, messageId: 'reexport' });
            }
          },
          ExportAllDeclaration(node) {
            const source = node.source.value;
            if (source === 'effect') {
              context.report({ node, messageId: 'barrel' });
            } else if (subpath.test(source) && node.exported === null) {
              context.report({ node, messageId: 'reexport' });
            }
          },
        };
      },
    },
  },
};
