const equality = new Set(['===', '!==', '==', '!=']);

function isTypeof(node) {
  return node.type === 'UnaryExpression' && node.operator === 'typeof';
}

function isObjectLiteral(node) {
  return node?.type === 'Literal' && node.value === 'object';
}

function memberName(member) {
  return member.computed ? member.property.value : member.property.name;
}

// Matches JSON and globalThis.JSON, whatever whitespace or comments separate them.
function isJson(node) {
  return (
    (node?.type === 'Identifier' && node.name === 'JSON') ||
    (node?.type === 'MemberExpression' &&
      node.object.type === 'Identifier' &&
      node.object.name === 'globalThis' &&
      memberName(node) === 'JSON')
  );
}

// Matches `{ parse }` or `{ parse: alias }` destructured from JSON.
function destructuresParse(pattern, source) {
  return (
    pattern.type === 'ObjectPattern' &&
    isJson(source) &&
    pattern.properties.some(
      (property) =>
        property.type === 'Property' &&
        (property.computed ? property.key.value : property.key.name) ===
          'parse',
    )
  );
}

export default {
  meta: { name: 'effect-boundaries' },
  rules: {
    'no-object-typeof-guard': {
      meta: {
        type: 'suggestion',
        schema: [],
        messages: {
          guard:
            'Decode unknown values with Schema, or narrow them with the Predicate module, instead of a typeof "object" guard.',
        },
      },
      create(context) {
        return {
          BinaryExpression(node) {
            if (
              equality.has(node.operator) &&
              ((isTypeof(node.left) && isObjectLiteral(node.right)) ||
                (isTypeof(node.right) && isObjectLiteral(node.left)))
            ) {
              context.report({ node, messageId: 'guard' });
            }
          },
          SwitchStatement(node) {
            if (!isTypeof(node.discriminant)) {
              return;
            }
            for (const switchCase of node.cases) {
              if (isObjectLiteral(switchCase.test)) {
                context.report({ node: switchCase, messageId: 'guard' });
              }
            }
          },
        };
      },
    },
    'no-json-parse': {
      meta: {
        type: 'suggestion',
        schema: [],
        messages: {
          parse:
            'Decode JSON text with Schema.fromJsonString(schema), or Schema.UnknownFromJsonString for unknown shapes, instead of JSON.parse.',
        },
      },
      create(context) {
        return {
          // Calls, aliases and callbacks all reference JSON.parse.
          MemberExpression(node) {
            if (isJson(node.object) && memberName(node) === 'parse') {
              context.report({ node, messageId: 'parse' });
            }
          },
          VariableDeclarator(node) {
            if (destructuresParse(node.id, node.init)) {
              context.report({ node, messageId: 'parse' });
            }
          },
          AssignmentExpression(node) {
            if (destructuresParse(node.left, node.right)) {
              context.report({ node, messageId: 'parse' });
            }
          },
          // A destructured parameter defaulting to JSON.
          AssignmentPattern(node) {
            if (destructuresParse(node.left, node.right)) {
              context.report({ node, messageId: 'parse' });
            }
          },
        };
      },
    },
  },
};
