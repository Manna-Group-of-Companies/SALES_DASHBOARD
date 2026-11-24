DECLARE @From AS DATETIME, @To AS DATETIME, @Rep AS NVARCHAR(155)
/* SELECT FROM [dbo].[OPOR] S0 WHERE */ SET @From = /* S0.DocDate */ '[%0]'
/* SELECT FROM [dbo].[OPOR] S1 WHERE */ SET @To = /* S1.DocDate */ '[%1]'
/* SELECT FROM [dbo].[OSLP] S2 WHERE */ SET @Rep = /* S2.SlpName */ '[%2]'
IF @To < @From SET @To = '99991231'
SET @Rep = LTRIM(RTRIM(ISNULL(@Rep, '')))

DECLARE @Rows TABLE (PoEntry INT, PoNo INT, PoDate DATETIME, DueDate DATETIME, Rep NVARCHAR(155), Customer NVARCHAR(200), SoNo INT, ErpOrder NVARCHAR(100), Supplier NVARCHAR(200), PoTotal NUMERIC(19, 6), DaysOpen INT)

INSERT INTO @Rows
SELECT P.DocEntry, P.DocNum, P.DocDate, P.DocDueDate, ISNULL(R.SlpName, N'-No Sales Employee-'), ISNULL(S.CardName, N''), S.DocNum, P.NumAtCard, P.CardName, P.DocTotal, DATEDIFF(day, P.DocDate, GETDATE())
FROM OPOR P
LEFT JOIN ORDR S ON CAST(S.DocEntry AS NVARCHAR(11)) = P.U_MannaMtSo
LEFT JOIN OSLP R ON R.SlpCode = CASE WHEN S.DocEntry IS NOT NULL THEN S.SlpCode ELSE P.SlpCode END
WHERE P.DocStatus = 'O' AND P.CANCELED = 'N' AND P.DocDate >= @From AND P.DocDate <= @To
	AND (@Rep = '' OR @Rep = '*' OR R.SlpName = @Rep)

SELECT T.PoNo AS [PO No.], T.PoDate AS [PO Date], T.DueDate AS [Delivery Date], T.Rep AS [Representative], T.Customer AS [Customer], T.SoNo AS [Sales Order No.], T.ErpOrder AS [ERPNext Order], T.Supplier AS [Supplier], T.PoTotal AS [PO Total], T.DaysOpen AS [Days Open]
FROM @Rows T
ORDER BY T.Rep, T.PoDate, T.PoNo
