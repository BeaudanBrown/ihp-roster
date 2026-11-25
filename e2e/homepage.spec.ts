import { test, expect } from '@playwright/test';

test.describe('Homepage', () => {
    test('welcomes visitors and links to sign in without offering public access', async ({ page }) => {
        await page.goto('/');
        await expect(page).toHaveTitle(/Bepis/);
        await expect(page.locator('h1')).toContainText('Bepis');
        await expect(page.locator('body')).not.toContainText('Sign in with an invited account');
        await expect(page.locator('a', { hasText: 'Request Access' })).toHaveCount(0);

        const signInLink = page.locator('a', { hasText: 'Sign In' });
        await expect(signInLink).toBeVisible();
        await signInLink.click();
        await expect(page).toHaveURL(/NewSession/);
        await expect(page.locator('#email')).toBeVisible();
    });
});
