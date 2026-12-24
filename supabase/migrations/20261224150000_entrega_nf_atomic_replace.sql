-- Gestão de Entregas: elimina cópia integral comprovada e serializa o salvamento de NFs.
-- O agrupamento existente no cliente usa a mesma chave de sete colunas.
-- A migração não elimina itens distintos da mesma nota e não soma cópias.
lock table public.entrega_nf_atual in share row exclusive mode;

do $cleanup$
declare
  v_count integer;
  v_expected integer;
  v_batches integer;
  v_first timestamptz;
  v_last timestamptz;
  v_deleted integer;
begin
  select count(*),count(distinct atualizado_em),min(atualizado_em),max(atualizado_em)
  into v_count,v_batches,v_first,v_last
  from public.entrega_nf_atual;

  if exists (
    select 1 from public.entrega_nf_atual
    group by classificacao,digitacao,documento,fornecedor,codigo,produto,natureza
    having count(*) > 1
  ) then
    select qtd_linhas_tratadas into v_expected
    from public.entrega_nf_meta where id=1;
    if coalesce(v_expected,0) < 1 or v_batches <> 2 or v_count <> v_expected * 2
       or (select count(*) from public.entrega_nf_atual where atualizado_em=v_first) <> v_expected
       or (select count(*) from public.entrega_nf_atual where atualizado_em=v_last) <> v_expected
       or (select count(distinct (classificacao,digitacao,documento,fornecedor,codigo,produto,natureza))
           from public.entrega_nf_atual where atualizado_em=v_first) <> v_expected
       or exists (
         select classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza
         from public.entrega_nf_atual where atualizado_em=v_first
         except all
         select classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza
         from public.entrega_nf_atual where atualizado_em=v_last
       ) then
      raise exception 'NF_DUPLICIDADE_NAO_IDENTICA: revisar antes de corrigir';
    end if;

    delete from public.entrega_nf_atual where atualizado_em=v_last;
    get diagnostics v_deleted=row_count;
    if v_deleted <> v_expected then
      raise exception 'NF_LIMPEZA_INCOMPLETA';
    end if;

    update public.entrega_nf_meta
    set qtd_lancadas=(select count(*) from public.entrega_nf_atual where classificacao='LANÇADA'),
        qtd_pre_notas=(select count(*) from public.entrega_nf_atual where classificacao='PRÉ NOTA')
    where id=1;
  end if;
end;
$cleanup$;

-- Garantia adicional para todos os escritores, inclusive clientes antigos.
create unique index if not exists entrega_nf_atual_chave_unica
on public.entrega_nf_atual(classificacao,digitacao,documento,fornecedor,codigo,produto,natureza)
nulls not distinct;

CREATE OR REPLACE FUNCTION public.entrega_salvar_nf_atual(p_arquivo_nome text, p_qtd_linhas_brutas integer, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_total integer;
  v_lancadas integer;
  v_pre_notas integer;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'NF_ROWS_INVALIDO';
  end if;

  if jsonb_array_length(p_rows) > 50000 then
    raise exception 'NF_LIMITE_LINHAS';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_rows) as x(classificacao text, digitacao text, documento text, fornecedor text, codigo text, produto text, qnt numeric, natureza text)
    where public.entrega_nf_natureza_valida(x.natureza)
      and upper(trim(coalesce(x.classificacao,''))) not in ('LANÇADA','PRÉ NOTA')
  ) then
    raise exception 'NF_CLASSIFICACAO_INVALIDA';
  end if;

  select count(*)::int
    into v_total
  from jsonb_to_recordset(p_rows) as x(classificacao text, digitacao text, documento text, fornecedor text, codigo text, produto text, qnt numeric, natureza text)
  where public.entrega_nf_natureza_valida(x.natureza);

  if v_total < 1 then
    raise exception 'NF_SEM_NATUREZA_ELEGIVEL';
  end if;

  -- Serializa a substituicao integral: uma chamada aguarda a outra antes do DELETE.
  lock table public.entrega_nf_atual in share row exclusive mode;

  delete from public.entrega_nf_atual
  where id is not null;

  insert into public.entrega_nf_atual(
    classificacao, digitacao, documento, fornecedor, codigo, produto, qnt, natureza, atualizado_em
  )
  select
    upper(trim(coalesce(x.classificacao,''))),
    case when nullif(trim(coalesce(x.digitacao,'')),'') is null then null else x.digitacao::date end,
    left(trim(coalesce(x.documento,'')), 160),
    left(trim(coalesce(x.fornecedor,'')), 500),
    left(trim(coalesce(x.codigo,'')), 160),
    left(trim(coalesce(x.produto,'')), 700),
    coalesce(x.qnt, 0),
    upper(left(trim(coalesce(x.natureza,'')), 300)),
    now()
  from jsonb_to_recordset(p_rows) as x(
    classificacao text,
    digitacao text,
    documento text,
    fornecedor text,
    codigo text,
    produto text,
    qnt numeric,
    natureza text
  )
  where public.entrega_nf_natureza_valida(x.natureza);

  select
    count(*) filter (where classificacao = 'LANÇADA'),
    count(*) filter (where classificacao = 'PRÉ NOTA')
  into v_lancadas, v_pre_notas
  from public.entrega_nf_atual;

  insert into public.entrega_nf_meta(
    id, arquivo_nome, qtd_linhas_brutas, qtd_linhas_tratadas, qtd_lancadas, qtd_pre_notas, atualizado_em
  ) values (
    1,
    left(coalesce(nullif(trim(p_arquivo_nome),''),'NF.xlsx'),255),
    greatest(coalesce(p_qtd_linhas_brutas,0),0),
    v_total,
    coalesce(v_lancadas,0),
    coalesce(v_pre_notas,0),
    now()
  )
  on conflict (id) do update set
    arquivo_nome = excluded.arquivo_nome,
    qtd_linhas_brutas = excluded.qtd_linhas_brutas,
    qtd_linhas_tratadas = excluded.qtd_linhas_tratadas,
    qtd_lancadas = excluded.qtd_lancadas,
    qtd_pre_notas = excluded.qtd_pre_notas,
    atualizado_em = now();

  return jsonb_build_object(
    'ok', true,
    'linhas_brutas', greatest(coalesce(p_qtd_linhas_brutas,0),0),
    'linhas_tratadas', v_total,
    'lancadas', coalesce(v_lancadas,0),
    'pre_notas', coalesce(v_pre_notas,0)
  );
end;
$function$;

