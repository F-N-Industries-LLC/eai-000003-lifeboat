/** Link routing rules (F6): editing them and testing an address. Applying them is in ../routing-runner.ts. */
import { createRule, deleteRule, reorderRule, updateRule } from '../../core/document';
import { route } from '../../core/routing';
import { loadDocument, updateDocument } from '../../storage/store';
import type { FeatureModule } from '../feature';
import { showPanel } from '../panel';
import { pushUndo } from '../undo';

export const routingFeature: FeatureModule = {
  id: 'routing',

  handlers: {
    'rule.create': (input) => updateDocument((doc, now) => createRule(doc, input, now)),
    'rule.update': ({ id, patch }) => updateDocument((doc, now) => updateRule(doc, id, patch, now)),
    'rule.reorder': ({ id, index }) => updateDocument((doc, now) => reorderRule(doc, id, index, now)),
    'rule.delete': async ({ id }) => {
      const records = await updateDocument((doc, now) => deleteRule(doc, id, now));
      return pushUndo({ label: 'Deleted a routing rule', records });
    },
    // The test field: which rule a pasted address would trigger, or the fallback.
    'routing.test': async ({ url }) => {
      const doc = await loadDocument();
      return route({ url: url.trim(), sourceApp: null, rules: doc.rules, spaceIds: doc.spaces.map((s) => s.id), fallback: doc.routingFallback });
    },
    'routing.setFallback': ({ kind }) =>
      updateDocument((doc) => {
        doc.routingFallback = { ...doc.routingFallback, kind };
      }),
  },

  commands: {
    'routing.open': ({ windowId }) => showPanel('settings', 'routing', windowId),
  },
};
