/**
 * A small JSON Schema reader, enough for shared/schema/backup.schema.json: the
 * extension validates against the shared schema file itself, bundled at build
 * time, and never against a hand-copied list of rules. It interprets the
 * schema at run time without generating code, so it works under the
 * extension's content security policy (no eval).
 *
 * Supported keywords: type, const, enum, required, properties,
 * additionalProperties, items, minLength, pattern, minimum, format
 * (date-time), oneOf, $ref (to #/$defs/...). An unsupported keyword that would
 * change the verdict makes `assertSupported` throw, and a unit test runs that
 * against the shared schema, so a schema change cannot go unnoticed.
 */
import { isRecord } from './util';

export type JsonSchema = Record<string, unknown>;

export interface SchemaIssue {
  /** JSON Pointer to the value that failed, for example `/items/3/id`. */
  path: string;
  message: string;
}

const SUPPORTED = new Set([
  '$schema',
  '$id',
  '$defs',
  '$ref',
  'title',
  'description',
  'type',
  'const',
  'enum',
  'required',
  'properties',
  'additionalProperties',
  'items',
  'minLength',
  'pattern',
  'minimum',
  'format',
  'oneOf',
]);

/** Throws when the schema uses a keyword this reader does not implement. */
export function assertSupported(schema: unknown, at = '#'): void {
  if (typeof schema === 'boolean') return;
  if (!isRecord(schema)) throw new Error(`Schema at ${at} is not an object`);
  for (const [key, value] of Object.entries(schema)) {
    if (!SUPPORTED.has(key)) throw new Error(`Unsupported JSON Schema keyword "${key}" at ${at}`);
    if (key === 'properties' || key === '$defs') {
      if (!isRecord(value)) throw new Error(`"${key}" at ${at} is not an object`);
      for (const [name, sub] of Object.entries(value)) assertSupported(sub, `${at}/${key}/${name}`);
    } else if (key === 'items' || key === 'additionalProperties') {
      assertSupported(value, `${at}/${key}`);
    } else if (key === 'oneOf') {
      if (!Array.isArray(value)) throw new Error(`"oneOf" at ${at} is not an array`);
      value.forEach((sub, index) => assertSupported(sub, `${at}/oneOf/${index}`));
    } else if (key === 'format' && value !== 'date-time') {
      throw new Error(`Unsupported format "${String(value)}" at ${at}`);
    }
  }
}

function typeOf(value: unknown): string {
  if (value === null) return 'null';
  if (Array.isArray(value)) return 'array';
  if (typeof value === 'number') return Number.isInteger(value) ? 'integer' : 'number';
  return typeof value;
}

function matchesType(value: unknown, wanted: string): boolean {
  const actual = typeOf(value);
  if (wanted === 'number') return actual === 'number' || actual === 'integer';
  return actual === wanted;
}

function deepEqual(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (typeof a !== typeof b || a === null || b === null || typeof a !== 'object') return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  if (Array.isArray(a) && Array.isArray(b)) {
    return a.length === b.length && a.every((value, index) => deepEqual(value, b[index]));
  }
  const ka = Object.keys(a as object);
  const kb = Object.keys(b as object);
  return (
    ka.length === kb.length &&
    ka.every((key) => deepEqual((a as Record<string, unknown>)[key], (b as Record<string, unknown>)[key]))
  );
}

// RFC 3339 date-time, as JSON Schema's "date-time" format means it.
const DATE_TIME =
  /^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$/;

export function isDateTime(value: string): boolean {
  const m = DATE_TIME.exec(value);
  if (!m) return false;
  const [year, month, day, hour, minute, second] = [m[1], m[2], m[3], m[4], m[5], m[6]].map(Number) as [
    number,
    number,
    number,
    number,
    number,
    number,
  ];
  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 60) return false;
  const leap = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] as number;
  return day >= 1 && day <= days;
}

const patternCache = new Map<string, RegExp>();

function compiled(pattern: string): RegExp {
  let re = patternCache.get(pattern);
  if (!re) {
    re = new RegExp(pattern, 'u');
    patternCache.set(pattern, re);
  }
  return re;
}

function escapePointer(key: string): string {
  return key.replace(/~/g, '~0').replace(/\//g, '~1');
}

export class SchemaValidator {
  private readonly root: JsonSchema;

  constructor(root: JsonSchema) {
    this.root = root;
  }

  /** Every way `value` breaks the schema; an empty list means it is valid. */
  validate(value: unknown, maxIssues = 20): SchemaIssue[] {
    const issues: SchemaIssue[] = [];
    this.check(value, this.root, '', issues, maxIssues);
    return issues;
  }

  isValid(value: unknown): boolean {
    return this.validate(value, 1).length === 0;
  }

  private resolve(ref: string): unknown {
    if (!ref.startsWith('#/')) throw new Error(`Unsupported $ref "${ref}"`);
    let node: unknown = this.root;
    for (const part of ref.slice(2).split('/')) {
      node = isRecord(node) ? node[part.replace(/~1/g, '/').replace(/~0/g, '~')] : undefined;
    }
    if (node === undefined) throw new Error(`Unresolved $ref "${ref}"`);
    return node;
  }

  private check(value: unknown, schema: unknown, path: string, issues: SchemaIssue[], max: number): void {
    if (issues.length >= max) return;
    if (schema === true) return;
    if (schema === false) {
      issues.push({ path, message: 'is not allowed' });
      return;
    }
    if (!isRecord(schema)) return;
    const fail = (message: string): void => {
      if (issues.length < max) issues.push({ path, message });
    };

    if (typeof schema.$ref === 'string') this.check(value, this.resolve(schema.$ref), path, issues, max);

    if (schema.type !== undefined) {
      const wanted = Array.isArray(schema.type) ? (schema.type as string[]) : [schema.type as string];
      if (!wanted.some((type) => matchesType(value, type))) {
        fail(`must be ${wanted.join(' or ')}, not ${typeOf(value)}`);
        return;
      }
    }
    if ('const' in schema && !deepEqual(value, schema.const)) fail(`must be ${JSON.stringify(schema.const)}`);
    if (Array.isArray(schema.enum) && !schema.enum.some((option) => deepEqual(value, option))) {
      fail(`must be one of ${schema.enum.map((option) => JSON.stringify(option)).join(', ')}`);
    }

    if (typeof value === 'string') {
      if (typeof schema.minLength === 'number' && [...value].length < schema.minLength) {
        fail(`must be at least ${schema.minLength} character${schema.minLength === 1 ? '' : 's'} long`);
      }
      if (typeof schema.pattern === 'string' && !compiled(schema.pattern).test(value)) {
        fail(`does not have the required form (${schema.pattern})`);
      }
      if (schema.format === 'date-time' && !isDateTime(value)) fail('is not a date and time');
    }
    if (typeof value === 'number' && typeof schema.minimum === 'number' && value < schema.minimum) {
      fail(`must be at least ${schema.minimum}`);
    }

    if (Array.isArray(value) && schema.items !== undefined) {
      for (let i = 0; i < value.length && issues.length < max; i++) {
        this.check(value[i], schema.items, `${path}/${i}`, issues, max);
      }
    }

    if (isRecord(value)) {
      if (Array.isArray(schema.required)) {
        for (const key of schema.required as string[]) {
          if (!(key in value)) fail(`is missing "${key}"`);
        }
      }
      const properties = isRecord(schema.properties) ? schema.properties : {};
      for (const [key, sub] of Object.entries(properties)) {
        if (key in value) this.check(value[key], sub, `${path}/${escapePointer(key)}`, issues, max);
      }
      const additional = schema.additionalProperties;
      if (additional !== undefined && additional !== true) {
        for (const key of Object.keys(value)) {
          if (!(key in properties)) this.check(value[key], additional, `${path}/${escapePointer(key)}`, issues, max);
        }
      }
    }

    if (Array.isArray(schema.oneOf)) {
      let passing = 0;
      for (const option of schema.oneOf) {
        const sub: SchemaIssue[] = [];
        this.check(value, option, path, sub, 1);
        if (sub.length === 0) passing++;
      }
      if (passing !== 1) fail(passing === 0 ? 'matches none of the allowed forms' : 'matches more than one allowed form');
    }
  }
}
