-- Registra la factura, sus lineas y el numero en una unica transaccion.
-- No modifica facturas ni contadores existentes durante la migracion.
create or replace function public.create_fer_invoice_atomic(p_invoice jsonb, p_items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_id uuid := (p_invoice->>'id')::uuid;
  v_year integer := (p_invoice->>'fiscal_year')::integer;
  v_type text := p_invoice->>'invoice_type';
  v_counter text;
  v_prefix text;
  v_next integer;
  v_sequence integer;
  v_number text;
  v_existing public.invoices%rowtype;
  v_saved public.invoices%rowtype;
  v_item public.invoice_items%rowtype;
  v_input public.invoices%rowtype;
  v_max integer;
  v_items jsonb;
begin
  if v_id is null or v_year is null or v_type not in ('invoice', 'proforma', 'credit_note')
     or jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Datos de factura incompletos';
  end if;

  v_counter := case v_type
    when 'proforma' then 'proforma_counters'
    when 'credit_note' then 'credit_note_counters'
    else 'invoice_counters' end;
  v_prefix := case v_type
    when 'proforma' then 'PRO-'
    when 'credit_note' then 'AB-'
    else 'FAC-' end;

  -- La fila del contador serializa las altas concurrentes del mismo ano y serie.
  execute format('insert into public.%I(year, prefix, next_sequence) values ($1, $2, 1) on conflict (year) do nothing', v_counter)
    using v_year, v_prefix;
  execute format('select prefix, next_sequence from public.%I where year = $1 for update', v_counter)
    into v_prefix, v_next using v_year;

  select * into v_existing from public.invoices where id = v_id;
  if found then
    select coalesce(jsonb_agg(to_jsonb(i) - 'id' - 'invoice_id' - 'created_at' order by i.line_number), '[]'::jsonb)
      into v_items from public.invoice_items i where i.invoice_id = v_id;
    if v_existing.fiscal_year <> v_year or v_existing.invoice_type <> v_type
       or v_existing.client_name is distinct from p_invoice->>'client_name'
       or v_existing.invoice_date::text is distinct from p_invoice->>'invoice_date'
       or v_existing.total is distinct from (p_invoice->>'total')::numeric
       or v_items is distinct from p_items then
      raise exception 'Identificador de registro reutilizado con otra factura';
    end if;
    select coalesce(jsonb_agg(to_jsonb(i) order by i.line_number), '[]'::jsonb)
      into v_items from public.invoice_items i where i.invoice_id = v_id;
    return jsonb_build_object('invoice', to_jsonb(v_existing) || jsonb_build_object('items', v_items), 'created', false);
  end if;

  select coalesce(max(sequence), 0) into v_max
    from public.invoices where fiscal_year = v_year and invoice_type = v_type;
  v_sequence := greatest(v_next, v_max + 1);
  v_number := v_prefix || v_year::text || '.' || v_sequence::text;
  v_input := jsonb_populate_record(null::public.invoices, p_invoice);

  insert into public.invoices (
    id, invoice_type, invoice_number, fiscal_year, sequence, invoice_date,
    client_id, client_name, client_tax_id, client_address, client_postal_code,
    client_city, client_email, payment_method, delivery_method, subtotal,
    vat_rate, vat_amount, withholding_rate, withholding_amount, total,
    status, notes, sent_by, sent_at, created_at
  ) values (
    v_id, v_type, v_number, v_year, v_sequence, v_input.invoice_date,
    v_input.client_id, v_input.client_name, v_input.client_tax_id, v_input.client_address,
    v_input.client_postal_code, v_input.client_city, v_input.client_email,
    v_input.payment_method, v_input.delivery_method, v_input.subtotal,
    v_input.vat_rate, v_input.vat_amount, v_input.withholding_rate,
    v_input.withholding_amount, v_input.total, v_input.status, v_input.notes,
    v_input.sent_by, v_input.sent_at, v_input.created_at
  ) returning * into v_saved;

  for v_item in select * from jsonb_populate_recordset(null::public.invoice_items, p_items) loop
    insert into public.invoice_items (
      invoice_id, line_number, service_id, description, quantity, unit,
      unit_price, discount_rate, amount
    ) values (
      v_id, v_item.line_number, v_item.service_id, v_item.description,
      v_item.quantity, v_item.unit, v_item.unit_price, v_item.discount_rate,
      v_item.amount
    );
  end loop;

  execute format('update public.%I set next_sequence = $1, updated_at = now() where year = $2', v_counter)
    using v_sequence + 1, v_year;
  select coalesce(jsonb_agg(to_jsonb(i) order by i.line_number), '[]'::jsonb)
    into v_items from public.invoice_items i where i.invoice_id = v_id;
  return jsonb_build_object('invoice', to_jsonb(v_saved) || jsonb_build_object('items', v_items), 'created', true);
end;
$$;

revoke all on function public.create_fer_invoice_atomic(jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.create_fer_invoice_atomic(jsonb, jsonb) to service_role;
notify pgrst, 'reload schema';
