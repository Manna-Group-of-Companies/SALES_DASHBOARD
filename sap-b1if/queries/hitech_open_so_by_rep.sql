DECLARE @From AS DATETIME, @To AS DATETIME, @Rep AS NVARCHAR(155)
/* SELECT FROM [dbo].[ORDR] S0 WHERE */ SET @From = /* S0.DocDate */ '[%0]'
/* SELECT FROM [dbo].[ORDR] S1 WHERE */ SET @To = /* S1.DocDate */ '[%1]'
/* SELECT FROM [dbo].[OSLP] S2 WHERE */ SET @Rep = /* S2.SlpName */ '[%2]'
IF @To < @From SET @To = '99991231'
SET @Rep = LTRIM(RTRIM(ISNULL(@Rep, '')))

DECLARE @Rows TABLE (SoNo INT, SoDate DATETIME, DueDate DATETIME, Rep NVARCHAR(155), Customer NVARCHAR(200), MannaSoNo NVARCHAR(50), ErpOrder NVARCHAR(100), Remarks NVARCHAR(254), SoTotal NUMERIC(19, 6), DaysOpen INT)

INSERT INTO @Rows
SELECT O.DocNum, O.DocDate, O.DocDueDate, ISNULL(R.SlpName, N'-No Sales Employee-'), O.CardName, O.U_MannaMtSoNo, O.NumAtCard, CAST(O.Comments AS NVARCHAR(254)), O.DocTotal, DATEDIFF(day, O.DocDate, GETDATE())
FROM ORDR O
LEFT JOIN OSLP R ON R.SlpCode = O.SlpCode
WHERE O.DocStatus = 'O' AND O.CANCELED = 'N' AND O.DocDate >= @From AND O.DocDate <= @To
	AND (@Rep = '' OR @Rep = '*' OR R.SlpName = @Rep)

SELECT T.SoNo AS [SO No.], T.SoDate AS [SO Date], T.DueDate AS [Delivery Date], T.Rep AS [Representative], T.Customer AS [Customer], T.MannaSoNo AS [Manna SO No.], T.ErpOrder AS [ERPNext Order], T.Remarks AS [Remarks], T.SoTotal AS [SO Total], T.DaysOpen AS [Days Open]
FROM @Rows T
ORDER BY T.Rep, T.SoDate, T.SoNo
