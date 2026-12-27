<?php

namespace App\Console\Commands;

use App\Models\Tenant;
use App\Models\User;
use App\Tenancy\TenantContext;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Validator;

/**
 * Creates a studio (tenant) and its first owner. This is the only way to do so
 * outside the demo seeder, which refuses to run in production. It is an
 * operator command on purpose: there is no public sign-up.
 *
 * The password is never an argument, which would leave it in shell history and
 * the process list: it is prompted for, or read from STUDIO_OWNER_PASSWORD.
 */
class CreateStudioCommand extends Command
{
    private const MIN_PASSWORD_LENGTH = 12;

    protected $signature = 'studio:create
        {name : The studio\'s display name}
        {slug : Its address, as in /tenants/{slug}}
        {owner-email : The owner\'s sign-in email}
        {--owner-name=Owner : The owner\'s name}
        {--timezone=UTC : IANA time zone, such as America/Toronto}
        {--currency=usd : Three-letter currency code}';

    protected $description = 'Create a studio and its owner';

    public function handle(): int
    {
        $password = (string) getenv('STUDIO_OWNER_PASSWORD');

        if ($password === '' && $this->input->isInteractive()) {
            $password = (string) $this->secret('Owner password (at least '.self::MIN_PASSWORD_LENGTH.' characters)');
        }

        $input = [
            'name' => $this->argument('name'),
            'slug' => $this->argument('slug'),
            'email' => $this->argument('owner-email'),
            'owner_name' => $this->option('owner-name'),
            'timezone' => $this->option('timezone'),
            'currency' => strtolower((string) $this->option('currency')),
            'password' => $password,
        ];

        $validator = Validator::make($input, [
            'name' => ['required', 'string', 'max:255'],
            // Soft-deleted studios still hold their slug (tenants_slug_unique).
            'slug' => ['required', 'max:63', 'regex:/^[a-z0-9]+(-[a-z0-9]+)*$/', 'unique:tenants,slug'],
            'email' => ['required', 'email', 'max:255'],
            'owner_name' => ['required', 'string', 'max:255'],
            'timezone' => ['required', 'timezone:all'],
            'currency' => ['required', 'regex:/^[a-z]{3}$/'],
            'password' => ['required', 'string', 'min:'.self::MIN_PASSWORD_LENGTH],
        ]);

        if ($validator->fails()) {
            foreach ($validator->errors()->all() as $error) {
                $this->error($error);
            }

            return self::FAILURE;
        }

        // One transaction, so a failed owner insert leaves no ownerless studio.
        DB::transaction(function () use ($input): void {
            $tenant = Tenant::query()->create([
                'name' => $input['name'],
                'slug' => $input['slug'],
                'timezone' => $input['timezone'],
                'currency' => $input['currency'],
            ]);

            TenantContext::run($tenant->id, fn () => User::query()->create([
                'tenant_id' => $tenant->id,
                'role' => 'owner',
                'name' => $input['owner_name'],
                'email' => $input['email'],
                'password_hash' => $input['password'], // hashed by the model cast
                'email_verified_at' => now(),
            ]));
        });

        $this->info("Created studio /tenants/{$input['slug']} with owner {$input['email']}.");
        $this->line('Before it can take bookings, the owner signs in and completes Stripe onboarding.');

        return self::SUCCESS;
    }
}
