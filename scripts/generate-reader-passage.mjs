import { readFileSync, writeFileSync } from 'node:fs'
import ts from 'typescript'

const input = new URL('../src/client/passage.ts', import.meta.url)
const output = new URL('../apps/ios/Paper/ReaderPassage.js', import.meta.url)
const { outputText } = ts.transpileModule(readFileSync(input, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, newLine: ts.NewLineKind.LineFeed },
  fileName: 'passage.ts',
})
const body = outputText.trimEnd().split('\n').map(line => line && `    ${line}`).join('\n')
const generated = `// Generated from src/client/passage.ts by npm run generate:reader-passage.
globalThis.paperPassage = (() => {
    const exports = {};
${body}
    return exports;
})();
`

if (process.argv.includes('--check')) {
  if (readFileSync(output, 'utf8') !== generated) {
    console.error('ReaderPassage.js is out of date. Run npm run generate:reader-passage.')
    process.exitCode = 1
  }
} else {
  writeFileSync(output, generated)
}
