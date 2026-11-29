# Validação da sincronização MRP

A instrução `INSERT ... ON CONFLICT DO UPDATE` pode acionar os gatilhos `AFTER` por comando de UPDATE e INSERT. O cache passa a reconstruir uma vez para a única linha válida da tabela de MRP. Mantemos o recálculo de resumo, alertas e recibo na mesma transação, sem ampliar o limite geral.

## Reprodução em ambiente descartável

1. Com esquema e rotinas equivalentes à produção, envie 8.550 registros fictícios, incluindo itens duplicados e ambos os formatos de data suportados. Compare a instrução antes e depois da migração, as linhas de cache (ignorando ID técnico), o resumo e os alertas. Conte as alocações na sequência do cache: 17.100 antes, 8.550 depois.
2. Em duas conexões, inicie o mesmo token ainda não aplicado. Mantenha a primeira transação aberta após executar a RPC; a segunda deve retornar `55P03` imediatamente. Depois de concluir a primeira, repetir o token deve retornar `VERSION_ALREADY_APPLIED`, sem nova reconstrução. Uma tentativa de gravar `ERRO` tardiamente não deve substituir o recibo bem-sucedido.
3. Tente um token anterior ao aplicado e uma carga nova com data inválida. O snapshot e o recibo anterior devem ser preservados.
4. Publique o resultado filtrado para Materiais na base de teste. Publicar novamente o mesmo conteúdo deve confirmar o mesmo ID, sem duplicá-lo.

A função que expõe a RPC classifica `55P03`, `57014` e `40001` como transitórios para esse fluxo. Validei os quatro passos em PostgreSQL 17 e as respostas HTTP com chamadas simuladas ao banco. Não use estes testes de escrita em produção.