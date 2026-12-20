import { execFileSync } from 'node:child_process';
import { join } from 'node:path';

function e2eDatabaseArgs() {
    const dbSocket = process.env.TEST_DB_SOCKET ?? join(process.cwd(), 'build', 'db');
    const dbName = process.env.TEST_DATABASE_NAME ?? 'app_e2e';
    return { dbSocket, dbName };
}

// Fixture SQL derives "today" from CURRENT_DATE, which follows the session
// TimeZone. The app shows the venue's operational day: Australia/Melbourne
// local time, starting at 06:00 (Application/Helper/TimeRules.hs). This POSIX
// zone is Melbourne shifted back six hours, including its DST transitions, so
// CURRENT_DATE is the seeded venues' current operational day at any UTC hour.
export const e2eOperationalDayTimeZone = '<+04>-4<+05>,M10.1.0/-4,M4.1.0/-3';

export function e2ePsqlEnv(): NodeJS.ProcessEnv {
    return { ...process.env, PGTZ: e2eOperationalDayTimeZone };
}

export function sqlString(value: string) {
    return `'${value.replace(/'/g, "''")}'`;
}

export function runSql(sql: string) {
    const { dbSocket, dbName } = e2eDatabaseArgs();
    execFileSync('psql', ['-h', dbSocket, dbName, '-v', 'ON_ERROR_STOP=1', '-c', sql], {
        env: e2ePsqlEnv(),
        stdio: 'inherit',
    });
}

export function querySql(sql: string) {
    const { dbSocket, dbName } = e2eDatabaseArgs();
    return execFileSync('psql', ['-h', dbSocket, dbName, '-v', 'ON_ERROR_STOP=1', '-At', '-c', sql], {
        encoding: 'utf8',
        env: e2ePsqlEnv(),
    }).trim();
}
