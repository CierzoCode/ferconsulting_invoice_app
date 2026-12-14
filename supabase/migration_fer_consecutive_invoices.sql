-- Aplicar después de migration_fer_atomic_invoice_registration.sql.
create or replace function public.preview_fer_invoice(p_year integer)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with numbering as (
    select coalesce(c.prefix, 'FAC-') as prefix,
           coalesce((select max(i.sequence) + 1 from public.invoices i
                     where i.fiscal_year = p_year and i.invoice_type = 'invoice'),
                    c.next_sequence, 1) as seq
    from (values (p_year)) as y(year)
    left join public.invoice_counters c on c.year = y.year
  )
  select jsonb_build_object('fiscal_year', p_year, 'prefix', prefix, 'sequence', seq,
                            'invoice_number', prefix || p_year::text || '.' || seq::text)
  from numbering;
$$;

create or replace function public.register_fer_invoice(p_invoice jsonb, p_items jsonb)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_year integer := (p_invoice->>'fiscal_year')::integer;
  v_preview jsonb;
  v_existing text;
begin
  if p_invoice->>'invoice_type' is distinct from 'invoice' then
    raise exception 'Se requiere una factura ordinaria';
  end if;
  insert into public.invoice_counters(year) values (v_year) on conflict (year) do nothing;
  perform 1 from public.invoice_counters where year = v_year for update;

  -- Un reintento conserva el número original aunque el contador ya haya avanzado.
  select invoice_number into v_existing from public.invoices
    where id = (p_invoice->>'id')::uuid;
  v_preview := public.preview_fer_invoice(v_year);
  if p_invoice->>'invoice_number' is distinct from coalesce(v_existing, v_preview->>'invoice_number') then
    return jsonb_build_object('conflict', v_preview);
  end if;
  if v_existing is null then
    update public.invoice_counters set next_sequence = (v_preview->>'sequence')::integer
      where year = v_year and next_sequence <> (v_preview->>'sequence')::integer;
  end if;
  return public.create_fer_invoice_atomic(p_invoice, p_items);
end;
$$;

revoke all on function public.preview_fer_invoice(integer), public.register_fer_invoice(jsonb,jsonb)
  from public, anon, authenticated;
grant execute on function public.preview_fer_invoice(integer), public.register_fer_invoice(jsonb,jsonb)
  to service_role;
notify pgrst, 'reload schema';
