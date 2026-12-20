import { execFileSync } from 'node:child_process';
import path from 'path';
import { e2ePsqlEnv } from './support/database';

export default function globalSetup() {
    const projectRoot = path.resolve(__dirname, '..');
    const dbSocket = process.env.TEST_DB_SOCKET ?? path.join(projectRoot, 'build', 'db');
    const seedFile = path.join(__dirname, 'fixtures', 'seed.sql');
    const dbName = process.env.TEST_DATABASE_NAME ?? 'app_e2e';

    console.log('E2E setup: seeding test data...');
    execFileSync('psql', ['-q', '-h', dbSocket, dbName, '-v', 'ON_ERROR_STOP=1', '-f', seedFile], {
        env: e2ePsqlEnv(),
        stdio: 'inherit',
    });
    console.log('E2E setup: done.');
}
