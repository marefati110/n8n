import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const rootDir = path.resolve(import.meta.dirname, '..');
const compiledAppDir = path.join(rootDir, 'compiled');
const cliPackagePath = path.join(rootDir, 'packages/cli/package.json');
const originalPackageJson = fs.readFileSync(cliPackagePath, 'utf8');

fs.rmSync(compiledAppDir, { recursive: true, force: true });

try {
	if (process.env.CI === 'true') {
		const cliPackageJson = JSON.parse(originalPackageJson);
		cliPackageJson.files.push('!dist/**/e2e.*');
		fs.writeFileSync(cliPackagePath, `${JSON.stringify(cliPackageJson, null, 2)}\n`);
	}

	execFileSync(
		'pnpm',
		[
			'--filter=n8n',
			'--prod',
			'--config.inject-workspace-packages=true',
			'--config.package-import-method=copy',
			'deploy',
			'--no-optional',
			'./compiled',
		],
		{
			cwd: rootDir,
			stdio: 'inherit',
			env: { ...process.env, NODE_ENV: 'production', DOCKER_BUILD: 'true' },
		},
	);
} finally {
	if (process.env.CI === 'true') fs.writeFileSync(cliPackagePath, originalPackageJson);
}

for (const file of [
	'pnpm-workspace.yaml',
	'pnpm-lock.yaml',
	'node_modules/.pnpm-workspace-state-v1.json',
]) {
	fs.rmSync(path.join(compiledAppDir, file), { force: true });
}
