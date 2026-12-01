# PDFemLoteTC

Projeto executado com PowerShell no Windows.

## Estrutura

- `Startup.bat`: inicia diretamente o script de exportação.
- `Main.ps1`: carrega as variáveis de `.env` e inicia `export_dcaPdfFromTeamcenter.ps1`.
- `export_dcaPdfFromTeamcenter.ps1`: busca e exporta PDFs do Teamcenter.
- `functions/`: pasta reservada para funções auxiliares em PowerShell.
- `.env.example`: modelo de variáveis de ambiente.

## Executar

Inicie pelo arquivo `Startup.bat`. Ele executa diretamente o script de exportação; informe os códigos dos itens quando solicitado. Ao terminar, a janela aguarda uma tecla antes de fechar. A exportação não gera planilha ou relatório CSV; os resultados ficam no console e os PDFs na pasta de saída configurada. Também é possível executar diretamente no PowerShell:

```powershell
.\Main.ps1
```

## Configuração

Use `.env.example` como modelo. Substitua os caminhos, URLs e credenciais de exemplo pelos valores do seu ambiente antes de executar; os domínios `.invalid` são placeholders e não conectam a servidores reais. Mantenha as credenciais no `.env`, que é ignorado pelo Git, e não compartilhe esse arquivo.
