import { useForm, usePage } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Field, Status, Submit } from '../../components/Form';
import type { Shared } from '../../layouts/AppLayout';
import SettingsLayout, { Section } from '../../layouts/SettingsLayout';

export default function Password() {
    const { status } = usePage<Shared>().props;
    const form = useForm({ current_password: '', password: '', password_confirmation: '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.put('/settings/password', {
            preserveScroll: true,
            onSuccess: () => form.reset(),
            onError: (errors) => {
                if (errors.password) form.reset('password', 'password_confirmation');
                if (errors.current_password) form.reset('current_password');
            },
        });
    }

    return (
        <SettingsLayout title="Password settings">
            <Section title="Update password" description="Ensure your account is using a long, random password to stay secure">
                <Status message={status} />
                <form onSubmit={submit} className="grid gap-5">
                    <Field
                        id="current_password"
                        type="password"
                        label="Current password"
                        autoComplete="current-password"
                        placeholder="Current password"
                        value={form.data.current_password}
                        onChange={(e) => form.setData('current_password', e.target.value)}
                        error={form.errors.current_password}
                    />
                    <Field
                        id="password"
                        type="password"
                        label="New password"
                        autoComplete="new-password"
                        placeholder="New password"
                        value={form.data.password}
                        onChange={(e) => form.setData('password', e.target.value)}
                        error={form.errors.password}
                    />
                    <Field
                        id="password_confirmation"
                        type="password"
                        label="Confirm password"
                        autoComplete="new-password"
                        placeholder="Confirm password"
                        value={form.data.password_confirmation}
                        onChange={(e) => form.setData('password_confirmation', e.target.value)}
                        error={form.errors.password_confirmation}
                    />
                    <Submit disabled={form.processing}>Save password</Submit>
                </form>
            </Section>
        </SettingsLayout>
    );
}
