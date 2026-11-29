-- PostgreSQL fires both statement-level UPDATE and INSERT triggers for an
-- UPSERT. The current MRP table has one row (id = 1), so rebuild only when that
-- row actually changes and retain the summary-before-cache order.
set local lock_timeout = '3s';
drop trigger entrega_mrp_atual_refresh_itens_cache_trg on public.entrega_mrp_atual;
create trigger trg_entrega_mrp_atual_refresh_z_itens_cache
  after insert or update of dados on public.entrega_mrp_atual
  for each row execute function public.entrega_mrp_atual_refresh_itens_cache();

CREATE OR REPLACE FUNCTION public.entrega_salvar_materiais_central_seguro(p_arquivo_nome text, p_rows jsonb, p_version_token text, p_source_updated_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
 SET statement_timeout TO '30s'
AS $function$
declare
  v_existing_token text;
  v_existing_status text;
  v_existing_updated_at timestamptz;
  v_rows integer;
begin
  if coalesce(trim(p_version_token), '') = '' then
    raise exception 'VERSION_TOKEN_OBRIGATORIO';
  end if;

  if not pg_try_advisory_xact_lock(hashtext('entrega:relatorio_mrp:sync')) then
    raise sqlstate '55P03' using message = 'MRP_SYNC_EM_ANDAMENTO';
  end if;

  select version_token, status, source_updated_at
    into v_existing_token, v_existing_status, v_existing_updated_at
  from public.entrega_central_sync_state
  where source_key = 'relatorio_mrp'
  for update;

  if v_existing_updated_at is not null and
     (p_source_updated_at is null or p_source_updated_at < v_existing_updated_at) then
    raise sqlstate '40001' using message = 'MRP_SOURCE_SUPERSEDED';
  end if;

  if coalesce(v_existing_token, '') = p_version_token
     and upper(coalesce(v_existing_status, '')) = 'ATUALIZADO' then

    -- Mesmo token: o cache/resumo não mudou. O FOR022 pode ter mudado;
    -- revalidar alertas sem extrair novamente todo o MRP do JSON.
    perform public.entrega_sincronizar_alertas_status_mrp();

    return jsonb_build_object(
      'ok', true,
      'skipped', true,
      'linhas', coalesce(jsonb_array_length(coalesce(p_rows, '[]'::jsonb)), 0),
      'reason', 'VERSION_ALREADY_APPLIED',
      'alerts_revalidated', true
    );
  end if;

  v_rows := coalesce(jsonb_array_length(coalesce(p_rows, '[]'::jsonb)), 0);

  insert into public.entrega_mrp_atual(
    id,
    arquivo_nome,
    qtd_linhas,
    dados,
    atualizado_em
  )
  values (
    1,
    coalesce(nullif(trim(p_arquivo_nome), ''), 'RELATORIO_MRP_CENTRAL'),
    v_rows,
    coalesce(p_rows, '[]'::jsonb),
    now()
  )
  on conflict (id) do update
  set arquivo_nome = excluded.arquivo_nome,
      qtd_linhas = excluded.qtd_linhas,
      dados = excluded.dados,
      atualizado_em = excluded.atualizado_em;

  -- Ambos os recálculos já são executados pelo gatilho AFTER INSERT/UPDATE
  -- da entrega_mrp_atual, na MESMA transação, antes de retornar da escrita.
  -- Evitar reconstrução e varredura dos alertas uma segunda vez.

  insert into public.entrega_central_sync_state(
    source_key,
    version_token,
    source_updated_at,
    synced_at,
    rows_count,
    status,
    error_message
  )
  values (
    'relatorio_mrp',
    p_version_token,
    p_source_updated_at,
    now(),
    v_rows,
    'ATUALIZADO',
    null
  )
  on conflict (source_key) do update
  set version_token = excluded.version_token,
      source_updated_at = excluded.source_updated_at,
      synced_at = excluded.synced_at,
      rows_count = excluded.rows_count,
      status = excluded.status,
      error_message = null;

  return jsonb_build_object(
    'ok', true,
    'skipped', false,
    'linhas', v_rows,
    'state_committed', true,
    'alerts_revalidated', true
  );
end;
$function$
;

-- A second caller may finish after the writer. Don't let its receipt
-- replace the active success (or overwrite a newer source timestamp).
create or replace function public.entrega_proteger_recibo_mrp()
returns trigger
language plpgsql
set search_path = public
as $function$
begin
  if old.source_key = 'relatorio_mrp' and (
       (old.source_updated_at is not null and
        (new.source_updated_at < old.source_updated_at or new.source_updated_at is null))
       or (old.status = 'ATUALIZADO' and new.version_token = old.version_token)
  ) then
    return old;
  end if;
  return new;
end;
$function$;

revoke all on function public.entrega_proteger_recibo_mrp() from public, anon, authenticated;
create trigger entrega_proteger_recibo_mrp_trg
before update on public.entrega_central_sync_state
for each row when (old.source_key = 'relatorio_mrp')
execute function public.entrega_proteger_recibo_mrp();
