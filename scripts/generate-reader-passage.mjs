import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import ts from 'typescript'

const input = new URL('../src/client/passage.ts', import.meta.url)
const outputs = ['../apps/ios/Paper/ReaderPassage.js', '../apps/android/app/src/main/assets/reader/ReaderPassage.js']
  .map(path => new URL(path, import.meta.url))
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

for (const output of outputs) {
  if (!process.argv.includes('--check')) {
    writeFileSync(output, generated)
  } else if (readFileSync(output, 'utf8') !== generated) {
    console.error(`${fileURLToPath(output)} is out of date. Run npm run generate:reader-passage.`)
    process.exitCode = 1
  }
}
