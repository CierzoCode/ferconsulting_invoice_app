-- Activa las facturas de abono de Fer Consulting con numeracion independiente.
create table if not exists public.credit_note_counters (
  year integer primary key,
  prefix text not null default 'AB-',
  next_sequence integer not null default 1,
  updated_at timestamptz not null default now()
);

alter table public.credit_note_counters enable row level security;
grant select, insert, update on public.credit_note_counters to service_role;

create or replace function public.reserve_credit_note_number(p_year integer, p_prefix text default 'AB-')
returns table(sequence integer, invoice_number text)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_sequence integer;
  v_prefix text;
begin
  insert into public.credit_note_counters(year, prefix, next_sequence)
  values (p_year, p_prefix, 1)
  on conflict (year) do nothing;

  update public.credit_note_counters
     set next_sequence = next_sequence + 1,
         updated_at = now()
   where year = p_year
   returning next_sequence - 1, prefix into v_sequence, v_prefix;

  return query select v_sequence, v_prefix || p_year::text || '.' || v_sequence::text;
end;
$$;

revoke all on function public.reserve_credit_note_number(integer, text) from public, anon, authenticated;
grant execute on function public.reserve_credit_note_number(integer, text) to service_role;

insert into public.credit_note_counters(year, prefix, next_sequence)
values (2026, 'AB-', 1)
on conflict (year) do nothing;

notify pgrst, 'reload schema';
