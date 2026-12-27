<?php

use App\Models\Tenant;
use App\Models\User;
use App\Tenancy\TenantContext;
use Illuminate\Testing\PendingCommand;

use function Pest\Laravel\artisan;

function createStudio(array $overrides = []): PendingCommand
{
    return artisan('studio:create', array_merge([
        'name' => 'North Studio',
        'slug' => 'north-studio',
        'owner-email' => 'owner@north.test',
        '--timezone' => 'America/Toronto',
        '--no-interaction' => true,
    ], $overrides));
}

beforeEach(fn () => putenv('STUDIO_OWNER_PASSWORD=a-long-enough-password'));
afterEach(fn () => putenv('STUDIO_OWNER_PASSWORD'));

test('it creates a studio whose owner can sign in', function () {
    createStudio()->assertExitCode(0)->run();

    $tenant = Tenant::query()->where('slug', 'north-studio')->firstOrFail();
    expect($tenant->stripe_onboarding_status)->toBe('not_started');

    $owner = TenantContext::run($tenant->id, fn () => User::query()->where('email', 'owner@north.test')->firstOrFail());
    expect($owner->role)->toBe('owner')
        ->and(password_verify('a-long-enough-password', $owner->password_hash))->toBeTrue();
});

test('it refuses a slug that is taken', function () {
    Tenant::factory()->create(['slug' => 'north-studio']);

    createStudio()->assertExitCode(1)->run();

    expect(Tenant::query()->where('slug', 'north-studio')->count())->toBe(1);
});

test('it refuses a short password or a bad slug and creates nothing', function (string $password, string $slug) {
    putenv("STUDIO_OWNER_PASSWORD={$password}");

    // Other tests leave committed studios behind, so compare with the count now.
    $before = Tenant::query()->count();

    createStudio(['slug' => $slug])->assertExitCode(1)->run();

    expect(Tenant::query()->count())->toBe($before);
})->with([
    'short password' => ['short', 'north-studio'],
    'no password' => ['', 'north-studio'],
    'bad slug' => ['a-long-enough-password', 'North Studio'],
]);
