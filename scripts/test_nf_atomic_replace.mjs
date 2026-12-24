// Teste isolado: npm install --no-save @electric-sql/pglite@0.3.14
// PGLITE_MODULE permite usar um pacote instalado fora do checkout.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const { PGlite } = await import(process.env.PGLITE_MODULE || "@electric-sql/pglite");
const migration = await readFile(new URL("../supabase/migrations/20261224150000_entrega_nf_atomic_replace.sql",import.meta.url),"utf8");
const fixture = `
create table public.entrega_nf_atual (
 id bigint generated always as identity primary key,
 classificacao text not null, digitacao date, documento text not null,
 fornecedor text not null, codigo text not null, produto text not null,
 qnt numeric not null, natureza text not null, atualizado_em timestamptz not null
);
create table public.entrega_nf_meta (
 id integer primary key, arquivo_nome text, qtd_linhas_brutas integer,
 qtd_linhas_tratadas integer, qtd_lancadas integer, qtd_pre_notas integer,
 atualizado_em timestamptz
);
create function public.entrega_nf_natureza_valida(text) returns boolean
language sql immutable as $$ select $1 = 'COMPRA DE MATERIA PRIMA' $$;
insert into public.entrega_nf_meta values (1,'fixture',5,3,4,2,now());
insert into public.entrega_nf_atual(classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza,atualizado_em)
select r.*, stamp from (values
 ('LANÇADA','2026-12-23'::date,'000050400','PEXTRON','00050140','FONTE',1,'COMPRA DE MATERIA PRIMA'),
 ('LANÇADA','2026-12-23'::date,'000050400','PEXTRON','00704996','RELE',1,'COMPRA DE MATERIA PRIMA'),
 ('PRÉ NOTA',null::date,'000050401','OUTRO','00704996','RELE',2,'COMPRA DE MATERIA PRIMA')
) r cross join (values ('2026-12-24 14:16:54+00'::timestamptz),('2026-12-24 14:16:55+00'::timestamptz)) t(stamp);
`;
const db = new PGlite();
await db.exec(fixture);
await db.exec("begin;"+migration+"commit;");
const summaries=async()=> (await db.query("select count(*)::int n, sum(qnt)::int qty from public.entrega_nf_atual")).rows[0];
assert.deepEqual(await summaries(),{n:3,qty:4});
assert.deepEqual((await db.query("select qtd_lancadas,qtd_pre_notas from public.entrega_nf_meta")).rows[0],{qtd_lancadas:2,qtd_pre_notas:1});
assert.deepEqual((await db.query("select id::int from public.entrega_nf_atual order by id")).rows.map(r=>r.id),[1,3,5]);
const rows=(await db.query("select classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza from public.entrega_nf_atual order by id")).rows.map(r=>({...r,digitacao:r.digitacao ? new Date(r.digitacao).toISOString().slice(0,10):null,qnt:Number(r.qnt)}));
for(let i=0;i<2;i++){
 await db.query("select public.entrega_salvar_nf_atual('fixture',5,$1::jsonb)",[JSON.stringify(rows)]);
 assert.deepEqual(await summaries(),{n:3,qty:4});
}
await assert.rejects(db.query("select public.entrega_salvar_nf_atual('fixture',6,$1::jsonb)",[JSON.stringify([...rows,{...rows[2],qnt:4}])]));
assert.deepEqual(await summaries(),{n:3,qty:4});
await assert.rejects(db.exec("insert into public.entrega_nf_atual(classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza,atualizado_em) select classificacao,digitacao,documento,fornecedor,codigo,produto,qnt,natureza,now() from public.entrega_nf_atual where digitacao is null"));
assert.deepEqual(await summaries(),{n:3,qty:4});
await db.exec("begin;"+migration+"commit;");
assert.deepEqual(await summaries(),{n:3,qty:4});
await db.close();
const inconsistent = new PGlite();
await inconsistent.exec(fixture);
await inconsistent.exec("update public.entrega_nf_atual set qnt=99 where id=2");
await assert.rejects(inconsistent.exec("begin;"+migration+"commit;"),/NF_DUPLICIDADE_NAO_IDENTICA/);
await inconsistent.exec("rollback");
assert.equal((await inconsistent.query("select count(*)::int n from public.entrega_nf_atual")).rows[0].n,6);
await inconsistent.close();
console.log("GESTAO_ENTREGAS_NF_ATOMIC_REPLACE_OK");
