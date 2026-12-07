import { useForm } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Field, Submit } from '../../components/Form';
import AuthLayout from '../../layouts/AuthLayout';

export default function ConfirmPassword() {
    const form = useForm({ password: '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.post('/confirm-password', { onFinish: () => form.reset('password') });
    }

    return (
        <AuthLayout
            title="Confirm your password"
            description="This is a secure area of the application. Please confirm your password before continuing."
        >
            <form onSubmit={submit} className="grid gap-5">
                <Field
                    id="password"
                    type="password"
                    label="Password"
                    required
                    autoFocus
                    autoComplete="current-password"
                    placeholder="Password"
                    value={form.data.password}
                    onChange={(e) => form.setData('password', e.target.value)}
                    error={form.errors.password}
                />
                <Submit disabled={form.processing}>Confirm password</Submit>
            </form>
        </AuthLayout>
    );
}
